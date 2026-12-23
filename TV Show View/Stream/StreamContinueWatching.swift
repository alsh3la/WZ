//
//  ContinueEntry.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//
//  ContinueWatching.swift
//  Recently watched titles (persisted), and the "Continue Watching" rail on Discover.
//

import SwiftUI

struct ContinueEntry: Codable, Identifiable, Hashable {
    /// Same as `CatalogItem.id`.
    var id: String
    var itemID: String
    var type: String
    var name: String
    var poster: URL?
    /// The episode's still. Optional so entries saved before this field existed still decode.
    var thumbnail: URL?
    var addonID: String
    var addonName: String
    /// The episode to resume, or (when `upNext`) the next one waiting.
    var episodeID: String
    var season: Int
    var number: Int
    var single: Bool     // a movie / title without episodes
    var upNext: Bool     // the previous episode is finished
    var updated: Date
    /// The show's IMDb id when the add-on's own id isn't one (Qrmzi, Qesset). Set only once it is confirmed
    /// (`StreamingHub.matchContinueWatching`). Optional so entries saved before it existed still decode.
    var imdb: String? = nil

    var catalogItem: CatalogItem {
        CatalogItem(itemID: itemID, type: type, name: name, poster: poster, addonID: addonID, addonName: addonName)
    }

    /// Best image for the vertical card: the poster, then the episode still. nil shows the first-letter placeholder.
    var cardImage: URL? { poster ?? thumbnail }

    /// Same title across add-ons and languages: keyed by the IMDb id when the id carries one (so an Arabic-titled
    /// and an English-titled entry of one show collapse into one card), else by type + id.
    var titleKey: String {
        if let imdb, !hasOwnIMDb { return "imdb|" + imdb }
        return Self.titleKey(itemID: itemID, type: type)
    }

    /// The add-on's id already carries an IMDb id.
    var hasOwnIMDb: Bool { Self.titleKey(itemID: itemID, type: type).hasPrefix("imdb|") }

    static func titleKey(itemID: String, type: String) -> String {
        if let r = itemID.range(of: #"tt\d{5,}"#, options: .regularExpression) { return "imdb|" + itemID[r] }
        return "\(type.lowercased())|\(itemID)"
    }
}

@MainActor
@Observable
final class ContinueStore {
    private(set) var entries: [ContinueEntry] = []

    @ObservationIgnored private let store: GrimStore
    /// Titles removed on this device: titleKey -> removal time. A merged copy from another device is only
    /// accepted when it is newer than the removal (watched again there), so a removed card stays removed.
    @ObservationIgnored private var tombstones: [String: Date] = [:]
    private static let tombstoneLifetime: TimeInterval = 180 * 24 * 60 * 60
    private static let maxTombstones = 300
    /// Add-on item id -> confirmed IMDb id, so a title played again after its card is gone is still recognised.
    @ObservationIgnored private var knownIMDb: [String: String]
    private static let knownIMDbKey = "continue.knownIMDb"

    init(store: GrimStore = .shared) {
        self.store = store
        knownIMDb = (UserDefaults.standard.dictionary(forKey: Self.knownIMDbKey) as? [String: String]) ?? [:]
        if let decoded = store.load([ContinueEntry].self, .continueWatching) {
            entries = Self.deduped(decoded)
            if entries.count != decoded.count { persist() }   // clean up old duplicates on disk too
        }
        tombstones = store.load([String: Date].self, .continueRemoved) ?? [:]
    }

    func record(_ new: ContinueEntry) {
        let entry = identified(new)
        entries.removeAll { $0.id == entry.id || $0.titleKey == entry.titleKey }
        entries.insert(entry, at: 0)
        if entries.count > 20 { entries = Array(entries.prefix(20)) }
        if tombstones.removeValue(forKey: entry.titleKey) != nil { persistTombstones() }
        persist()
    }

    /// Merges entries from another device: per title the most recently updated one wins.
    /// Titles removed here are skipped unless the remote copy is newer than the removal.
    func merge(_ remote: [ContinueEntry]) {
        var byID: [String: ContinueEntry] = [:]
        for e in entries { byID[e.id] = e }
        var tombstonesChanged = false
        for incoming in remote {
            let r = identified(incoming)
            if let removedAt = tombstones[r.titleKey] {
                if removedAt >= r.updated { continue }
                tombstones[r.titleKey] = nil   // watched again elsewhere after the removal
                tombstonesChanged = true
            }
            if let l = byID[r.id], l.updated >= r.updated { continue }
            byID[r.id] = r
        }
        entries = Array(Self.deduped(Array(byID.values)).prefix(20))
        if tombstonesChanged { persistTombstones() }
        persist()
    }

    /// Moves an existing entry to the front and stamps it "now" (so it also wins when syncing devices).
    func touch(_ id: String) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        var e = entries.remove(at: i)
        e.updated = Date()
        entries.insert(e, at: 0)
        persist()
        NotificationCenter.default.post(name: .streamSyncDirty, object: nil)   // Drive backup
    }

    /// Removes one card. A user removal leaves a tombstone and pushes the change to the backup.
    /// Trakt-built cards are left alone here: TraktSyncManager tracks their dismissal itself
    /// (and removes stale ones through this same call).
    func remove(_ id: String) {
        let removed = entries.filter { $0.id == id }
        entries.removeAll { $0.id == id }
        persist()
        let user = removed.filter { $0.addonID != TraktSyncManager.syntheticAddonID }
        guard !user.isEmpty else { return }
        let now = Date()
        for e in user { tombstones[e.titleKey] = now }
        persistTombstones()
        NotificationCenter.default.post(name: .streamSyncDirty, object: nil)   // Drive backup
    }

    /// Removes every entry of this title, whichever add-on it was opened from.
    func removeTitle(_ itemID: String, type: String) {
        let key = knownIMDb[itemID].map { "imdb|" + $0 } ?? ContinueEntry.titleKey(itemID: itemID, type: type)
        entries.removeAll { $0.titleKey == key }
        tombstones[key] = Date()   // another device's older copy must not bring it back
        persistTombstones()
        persist()
    }

    /// The add-on's link changed: its cards follow.
    func moveAddon(from old: String, to new: String) {
        guard entries.contains(where: { $0.addonID == old }) else { return }
        entries = Self.deduped(entries.map { e in
            guard e.addonID == old else { return e }
            var e = e
            e.addonID = new
            e.id = AddonMove.key(e.id, from: old, to: new) ?? e.id
            return e
        })
        persist()
    }

    /// IMDb id this add-on title was confirmed to be, if any.
    func confirmedIMDb(for itemID: String) -> String? { knownIMDb[itemID] }

    /// Remembers that this add-on title is the show with this IMDb id, and folds its duplicate card away.
    func confirm(itemID: String, isShow imdb: String) {
        knownIMDb[itemID] = imdb
        UserDefaults.standard.set(knownIMDb, forKey: Self.knownIMDbKey)
        entries = Self.deduped(entries.map(identified))
        persist()
    }

    private func identified(_ entry: ContinueEntry) -> ContinueEntry {
        guard !entry.hasOwnIMDb, let imdb = knownIMDb[entry.itemID] else { return entry }
        var e = entry
        e.imdb = imdb
        return e
    }

    /// Newest first, one entry per title (same IMDb id from two add-ons = one card).
    /// A card built from Trakt gives way to a real one: it has no poster and no add-on of its own.
    private static func deduped(_ list: [ContinueEntry]) -> [ContinueEntry] {
        let real = Set(list.filter { $0.addonID != TraktSyncManager.syntheticAddonID }.map(\.titleKey))
        var seen = Set<String>()
        return list.sorted { $0.updated > $1.updated }.filter { e in
            if e.addonID == TraktSyncManager.syntheticAddonID, real.contains(e.titleKey) { return false }
            return seen.insert(e.titleKey).inserted
        }
    }

    private func persist() {
        store.save(entries, .continueWatching)
    }

    private func persistTombstones() {
        let cutoff = Date().addingTimeInterval(-Self.tombstoneLifetime)
        tombstones = tombstones.filter { $0.value >= cutoff }
        if tombstones.count > Self.maxTombstones {
            let keep = tombstones.sorted { $0.value > $1.value }.prefix(Self.maxTombstones)
            tombstones = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        store.save(tombstones, .continueRemoved)
    }
}

struct ContinueRail: View {
    @Environment(StreamingHub.self) private var hub
    let entries: [ContinueEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Continue Watching")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(entries) { entry in
                        NavigationLink(value: entry.catalogItem) { ContinueCard(entry: entry) }
                            .buttonStyle(CardPressStyle())
                            .contextMenu {
                                PosterMenuButtons(item: entry.catalogItem)
                                Button(role: .destructive) { hub.history.remove(entry.id) } label: {
                                    Label("Remove from Continue Watching", systemImage: "xmark.circle")
                                }
                            }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

private struct ContinueCard: View {
    @Environment(StreamingHub.self) private var hub
    let entry: ContinueEntry

    private static let width: CGFloat = 118

    var body: some View {
        let _ = hub.progressVersion
        let progress = hub.engine.progress.entry(for: ProgressStore.key(entry.addonID, entry.episodeID))
        let ratio = (!entry.upNext ? progress.map { $0.duration > 0 ? min($0.position / $0.duration, 1) : 0 } : nil) ?? 0

        VStack(alignment: .leading, spacing: 8) {
            // PosterImage shows the first letter of the title when the URL is nil or fails to load.
            PosterImage(url: hub.posters.url(for: entry.id) ?? entry.cardImage, title: entry.name, item: entry.catalogItem)
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay(alignment: .bottom) {
                    if ratio > 0 {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.black.opacity(0.5))
                                Rectangle().fill(BS.link).frame(width: geo.size.width * ratio)
                            }
                        }
                        .frame(height: 4)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if hasNewEpisode {
                        Text("NEW")
                            .font(.system(size: 9, weight: .heavy, design: .rounded))
                            .foregroundColor(.white)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(Capsule().fill(BS.link))
                            .padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
            Text(entry.name)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
            Text(subtitle(progress))
                .font(.system(size: 11))
                .foregroundColor(BS.tertiary)
                .lineLimit(1)
        }
        .frame(width: Self.width)
        .contentShape(Rectangle())
    }

    /// You're caught up and the episode waiting is the newest one TVMaze says has aired.
    /// Uses TVMaze data already on this device (no network from here), so it shows once that show's data is cached.
    private var hasNewEpisode: Bool {
        guard entry.upNext, !entry.single, entry.type.lowercased() != "movie" else { return false }
        let tv = TVMazeStore.shared
        guard tv.isEnabled else { return false }
        let q = tv.query(showKey: entry.itemID, title: entry.name)
        var latest: (Int, Int)?
        for e in tv.episodes(for: q) where !e.isSpecial && e.hasAired {
            guard let n = e.number else { continue }
            if latest == nil || (e.season, n) > latest! { latest = (e.season, n) }
        }
        guard let latest else { return false }
        return latest == (entry.season, entry.number)
    }

    private func subtitle(_ progress: ProgressStore.Entry?) -> String {
        var bits: [String] = []
        if entry.upNext { bits.append("Up next") }
        if !entry.single { bits.append("S\(entry.season) · E\(entry.number)") }
        if !entry.upNext, let p = progress, p.duration > p.position {
            bits.append("\(max(Int((p.duration - p.position) / 60), 1)) min left")
        }
        return bits.joined(separator: " · ")
    }
}
