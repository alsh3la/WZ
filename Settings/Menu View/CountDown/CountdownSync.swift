//
//  CountdownSync.swift
//  Grim
//
//  Countdowns shared with Grim on the PC ("Transfer my Countdown list").
//    • CountdownList – the list as it's sent, and the merge. Same rules as CountdownMerge.cs in alsh3la/GrimDrop:
//                      the last edit wins, a deletion wins over older edits, repeating rounds aren't edits.
//    • CountdownStore (extension) – edit times, remembered deletions, taking in a merged list
//    • CountdownSync – the transfer, and merging by itself afterwards (on connect and after every change on either side)
//

import SwiftUI
import WidgetKit

// MARK: - List and merge

struct CountdownList: Codable {
    var v = 1
    var events: [CountdownEvent]
    /// Deleted countdowns: id → when (seconds since 2001, like the dates).
    var deleted: [String: Double]

    init(events: [CountdownEvent] = [], deleted: [String: Double] = [:]) {
        self.events = events
        self.deleted = deleted
    }

    private struct Lossy: Decodable {
        let event: CountdownEvent?
        init(from decoder: Decoder) throws { event = try? CountdownEvent(from: decoder) }
    }

    /// One countdown that can't be read doesn't lose the others.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = (try? c.decode(Int.self, forKey: .v)) ?? 1
        events = try c.decode([Lossy].self, forKey: .events).compactMap(\.event)
        deleted = (try? c.decode([String: Double].self, forKey: .deleted)) ?? [:]
    }

    static func merge(_ mine: CountdownList, _ other: CountdownList) -> CountdownList {
        var events: [CountdownEvent] = []
        var at: [UUID: Int] = [:]
        for e in mine.events + other.events {
            if let i = at[e.id] { events[i] = newer(events[i], e) } else {
                at[e.id] = events.count
                events.append(e)
            }
        }
        var deleted = mine.deleted.merging(other.deleted) { max($0, $1) }
        events.removeAll { e in
            guard let when = deleted[e.id.uuidString] else { return false }
            if e.editedAt > when { deleted[e.id.uuidString] = nil; return false }      // edited after it was deleted elsewhere
            return true
        }
        return CountdownList(events: events, deleted: deleted)
    }

    private static func newer(_ a: CountdownEvent, _ b: CountdownEvent) -> CountdownEvent {
        if a.editedAt != b.editedAt { return a.editedAt > b.editedAt ? a : b }
        if a.targetDate != b.targetDate { return a.targetDate > b.targetDate ? a : b }
        var out = a
        let all = Set(a.celebratedMilestones ?? []).union(b.celebratedMilestones ?? [])
        if !all.isEmpty { out.celebratedMilestones = all.sorted() }
        return out
    }

    /// Cut so each part fits in one Drop record; deletions go with the first.
    func parts(maxBytes: Int = 60_000) -> [String] {
        let encoder = JSONEncoder()
        var parts: [String] = []
        var batch: [CountdownEvent] = []
        var size = 0
        func flush() {
            let part = CountdownList(events: batch, deleted: parts.isEmpty ? deleted : [:])
            if let data = try? encoder.encode(part) { parts.append(String(decoding: data, as: UTF8.self)) }
            batch = []
            size = 0
        }
        for e in events {
            let bytes = (try? encoder.encode(e).count) ?? 0
            if !batch.isEmpty && size + bytes > maxBytes { flush() }
            batch.append(e)
            size += bytes
        }
        flush()
        return parts
    }

    static func parse(_ text: String) throws -> CountdownList {
        try JSONDecoder().decode(CountdownList.self, from: Data(text.utf8))
    }
}

extension CountdownEvent {
    /// Seconds since 2001. Countdowns from before edit times existed count from their creation.
    var editedAt: Double { (modifiedAt ?? createdAt)?.timeIntervalSinceReferenceDate ?? 0 }

    /// Everything a person can change, i.e. without the bookkeeping.
    fileprivate func sameContent(as other: CountdownEvent) -> Bool {
        var a = self, b = other
        a.modifiedAt = nil; b.modifiedAt = nil
        a.celebratedMilestones = nil; b.celebratedMilestones = nil
        return a == b
    }

    /// `self` is `old` moved to a later round by the clock (nextOccurrence), not edited.
    fileprivate func isNextRound(of old: CountdownEvent, now: Date) -> Bool {
        guard old.repeats, old.targetDate <= now, targetDate > old.targetDate else { return false }
        var a = self
        a.targetDate = old.targetDate
        a.createdAt = old.createdAt
        return a.sameContent(as: old)
    }
}

// MARK: - Store

extension Notification.Name {
    /// The saved list was changed by a merge; an open Countdowns screen reloads it.
    static let countdownsMerged = Notification.Name("CountdownsMerged")
    /// Someone changed the list on this iPhone.
    static let countdownsEdited = Notification.Name("CountdownsEdited")
}

extension CountdownStore {
    private static let deletedKey = "CountdownDeleted"
    /// How long a deletion is remembered, so a device that was away doesn't bring the countdown back.
    private static let keepDeletions: Double = 365 * 86_400

    static var deleted: [String: Double] {
        get { UserDefaults.standard.dictionary(forKey: deletedKey) as? [String: Double] ?? [:] }
        set {
            let now = Date().timeIntervalSinceReferenceDate
            UserDefaults.standard.set(newValue.filter { now - $0.value < keepDeletions }, forKey: deletedKey)
        }
    }

    /// The saved list exactly as it is (no migration, no new rounds).
    static func stored() -> [CountdownEvent] {
        UserDefaults.standard.data(forKey: storageKey).flatMap { try? JSONDecoder().decode([CountdownEvent].self, from: $0) } ?? []
    }

    /// Called by save(): gives edited countdowns their edit time and remembers the deleted ones, by comparing with the saved list.
    static func stamped(_ events: [CountdownEvent]) -> (events: [CountdownEvent], edited: Bool) {
        let now = Date()
        let before = Dictionary(stored().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out = events
        var edited = false
        for i in out.indices {
            if let old = before[out[i].id], out[i].sameContent(as: old) || out[i].isNextRound(of: old, now: now) {
                // Its edit time is fixed before createdAt moves with a new round.
                out[i].modifiedAt = old.modifiedAt ?? old.createdAt
            } else {
                out[i].modifiedAt = now
                edited = true
            }
        }
        let kept = Set(events.map(\.id))
        let gone = before.keys.filter { !kept.contains($0) }
        if !gone.isEmpty || edited {
            var all = deleted
            gone.forEach { all[$0.uuidString] = now.timeIntervalSinceReferenceDate }
            kept.forEach { all[$0.uuidString] = nil }
            deleted = all
        }
        return (out, edited || !gone.isEmpty)
    }

    static func list() -> CountdownList { CountdownList(events: stored(), deleted: deleted) }

    /// Merges a list from the PC into the saved one. Returns how many countdowns were added, changed or removed here.
    @discardableResult
    static func mergeIn(_ other: CountdownList) -> Int {
        let mine = list()
        var merged = CountdownList.merge(mine, other)
        rollRepeating(&merged.events)
        deleted = merged.deleted
        let before = Dictionary(mine.events.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let changed = merged.events.filter { before[$0.id] != $0 }
        let kept = Set(merged.events.map(\.id))
        let gone = mine.events.filter { !kept.contains($0.id) }
        guard !changed.isEmpty || !gone.isEmpty else { return 0 }
        write(merged.events)
        gone.forEach { NotificationManager.cancel(for: $0) }
        changed.compactMap { before[$0.id] }.forEach { NotificationManager.cancel(for: $0) }   // reminders it no longer has
        NotificationManager.rescheduleAll(merged.events)
        NotificationCenter.default.post(name: .countdownsMerged, object: nil)
        return changed.count + gone.count
    }
}

// MARK: - Sync

@MainActor
final class CountdownSync: ObservableObject {
    static let shared = CountdownSync()

    /// PCs that have the list: identity fingerprint → name. Only these merge by themselves.
    @Published private(set) var peers: [String: String] = UserDefaults.standard.dictionary(forKey: "countdowns.peers") as? [String: String] ?? [:]
    @Published private(set) var isBusy = false
    /// Result of the last transfer asked for by hand.
    @Published var message: String?
    @Published private(set) var failed = false

    private var drop: DropSession { .shared }
    private var pending: Task<Void, Never>?
    private var started = false

    /// Called once at launch.
    func start() {
        guard !started else { return }
        started = true
        drop.onCountdowns = { [weak self] text, peer in self?.receive(text, from: peer) ?? "Grim is closing." }
        drop.onConnected = { [weak self] name in
            guard let self, self.isShared(with: name) else { return }
            Task { try? await self.merge(with: name) }
        }
        NotificationCenter.default.addObserver(forName: .countdownsEdited, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendSoon() }
        }
    }

    func isShared(with name: String) -> Bool { drop.fingerprint(of: name).map { peers[$0] != nil } ?? false }

    /// A connected PC that can take the list (one that already shares it first).
    var pc: String? {
        let ready = drop.connected.map(\.displayName).filter { drop.isPC($0) && drop.knows("countdowns", on: $0) }
        return ready.first(where: isShared) ?? ready.first
    }

    /// A connected PC whose Grim is too old for this.
    var outdatedPC: String? {
        guard pc == nil else { return nil }
        return drop.connected.map(\.displayName).first { drop.isPC($0) && !drop.knows("countdowns", on: $0) }
    }

    /// "Transfer my Countdown list" / "Merge now".
    func transfer() async {
        guard let name = pc, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            guard let key = drop.fingerprint(of: name) else {
                throw DropError.rejected("Pair \(name) first: disconnect it in Mac Drop, connect again and choose Always Allow on both.")
            }
            let first = !isShared(with: name)
            let sent = CountdownStore.stored().count
            let came = try await merge(with: name)
            peers[key] = name
            UserDefaults.standard.set(peers, forKey: "countdowns.peers")
            failed = false
            let new = came == 0 ? "" : " \(came) changed here from the PC."
            message = first ? "\(sent) countdown\(sent == 1 ? "" : "s") on \(name).\(new) New ones merge by themselves."
                            : "Both lists are the same now.\(new)"
        } catch {
            failed = true
            message = error.localizedDescription
        }
    }

    /// Sends this list, then takes the merged one back.
    @discardableResult
    private func merge(with name: String) async throws -> Int {
        for part in CountdownStore.list().parts() { try await drop.pushCountdowns(part, to: name) }
        var changed = 0
        var part = 0, parts = 1
        while part < parts {
            let answer = try await drop.pullCountdowns(part: part, from: name)
            parts = min(answer.parts, 500)
            changed += CountdownStore.mergeIn(try CountdownList.parse(answer.text))
            part += 1
        }
        return changed
    }

    /// After a change here: a moment later (several quick edits go once) to every connected PC that shares the list.
    private func sendSoon() {
        pending?.cancel()
        pending = Task {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            for peer in drop.connected.map(\.displayName) where isShared(with: peer) && drop.knows("countdowns", on: peer) {
                do { for part in CountdownStore.list().parts() { try await drop.pushCountdowns(part, to: peer) } }
                catch {}                                    // the next connection merges everything
            }
        }
    }

    /// A change made on the PC. Returns why it was refused, or nil.
    private func receive(_ text: String, from peer: String) -> String? {
        guard isShared(with: peer) else { return "Tap “Transfer my Countdown list” on the iPhone first." }
        guard let list = try? CountdownList.parse(text) else { return "The iPhone couldn't read the list." }
        CountdownStore.mergeIn(list)
        return nil
    }
}

// MARK: - Card on the Countdowns screen

/// Shown while a PC with Grim is connected and doesn't have the list yet, and after a transfer until its result is dismissed.
struct CountdownTransferCard: View {
    @ObservedObject private var sync = CountdownSync.shared
    @ObservedObject private var drop = DropSession.shared

    var body: some View {
        if let message = sync.message {
            HStack(spacing: 12) {
                Image(systemName: sync.failed ? "exclamationmark.triangle" : "checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(sync.failed ? CDStyle.danger : CDStyle.done)
                Text(message).font(.system(size: 14)).foregroundColor(CDStyle.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { withAnimation { sync.message = nil } } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundColor(CDStyle.textTertiary)
                        .frame(width: 44, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Dismiss")
            }
            .padding(.leading, 16).padding(.vertical, 12).padding(.trailing, 4)
            .cdCard(radius: CDStyle.rowRadius)
        } else if let pc = sync.pc, !sync.isShared(with: pc) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                Task { await sync.transfer() }
            } label: {
                HStack(spacing: 14) {
                    Group {
                        if sync.isBusy { ProgressView() } else { Image(systemName: "desktopcomputer").font(.system(size: 18, weight: .medium)) }
                    }
                    .foregroundColor(CDStyle.accent)
                    .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Transfer my Countdown list").font(.system(size: 15, weight: .semibold)).foregroundColor(CDStyle.textPrimary)
                        Text("To \(pc). Both lists stay merged after that.").font(.system(size: 13)).foregroundColor(CDStyle.textSecondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
                .contentShape(Rectangle())
                .cdCard(radius: CDStyle.rowRadius)
            }
            .buttonStyle(CDPressStyle(scale: 0.985))
            .disabled(sync.isBusy)
        } else if let pc = sync.outdatedPC {
            Text("Update Grim on \(pc) to transfer your countdowns to it.")
                .font(.system(size: 13)).foregroundColor(CDStyle.textTertiary)
        }
    }
}
