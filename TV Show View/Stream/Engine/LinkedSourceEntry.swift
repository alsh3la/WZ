//
//  LinkedSourceEntry.swift
//  Grim
//
//  Created by rs on 30/10/2026.
//


//
//  LinkedSourceStore.swift
//  Grim
//
//  Beta: "Linked Source". Tells the app that a title (say, from the Nuvio catalog) is the same show as a title in
//  another add-on (say, Qrmzi, whose Arabic title no ID lookup can match). While the title plays, the linked
//  title's streams are asked for too and listed with the normal sources. The title page, episode ids and watch
//  progress stay the ones of the title you opened.
//
//  Episodes are matched by position: when the linked show has fewer episodes than this one (an add-on that only
//  lists the last seasons), it is aligned to the END, so the missing early episodes simply match nothing.
//
//  Keyed by CatalogItem.id like BackdropOverrideStore. Records keep a "removed" flag and a timestamp (newest wins
//  when merging devices). snapshot() / merge() are ready for StreamContinueBundle; until it carries them, links
//  stay on this device. Stored in GrimStore (`StoreKey.linkedSources`).
//

import SwiftUI
import UIKit

// MARK: - Store

struct LinkedSourceEntry: Codable, Identifiable, Hashable {
    /// `CatalogItem.id` of the title the user opened.
    var id: String
    /// The linked title (what `QrmziClient.detail(for:)` needs).
    var itemID: String
    var type: String
    var addonID: String
    var addonName: String
    var name: String
    var updated: Date
    var removed: Bool
    /// Catalog the linked title was picked from. Optional so records written before this existed still decode.
    var catalogName: String? = nil

    var catalogItem: CatalogItem {
        CatalogItem(itemID: itemID, type: type, name: name, poster: nil, addonID: addonID, addonName: addonName,
                    catalogName: catalogName)
    }
}

@MainActor
@Observable
final class LinkedSourceStore {
    private(set) var records: [String: LinkedSourceEntry] = [:]

    @ObservationIgnored private let store: GrimStore

    init(store: GrimStore = .shared) {
        self.store = store
        if let decoded = store.load([LinkedSourceEntry].self, .linkedSources) {
            records = Self.byID(Self.pruned(decoded))
        }
    }

    func link(for id: String) -> LinkedSourceEntry? {
        guard let r = records[id], !r.removed else { return nil }
        return r
    }

    func has(_ id: String) -> Bool { link(for: id) != nil }

    func set(_ target: CatalogItem, for id: String) {
        records[id] = LinkedSourceEntry(id: id, itemID: target.itemID, type: target.type, addonID: target.addonID,
                                        addonName: target.addonName, name: target.name, updated: Date(), removed: false,
                                        catalogName: target.catalogName)
        changed()
    }

    func clear(_ id: String) {
        guard has(id) else { return }
        records[id] = LinkedSourceEntry(id: id, itemID: "", type: "", addonID: "", addonName: "", name: "",
                                        updated: Date(), removed: true)
        changed()
    }

    /// The add-on's link changed: titles opened from it, and titles that borrow from it, follow.
    func moveAddon(from old: String, to new: String) {
        let moved = AddonMove.records(records, from: old, to: new, id: \.id, updated: \.updated)
        var out = moved ?? records
        var changed = moved != nil
        for (k, r) in out where r.addonID == old {
            out[k]?.addonID = new
            changed = true
        }
        guard changed else { return }
        records = out
        persist()
    }

    func snapshot() -> [LinkedSourceEntry] { Array(records.values) }

    func merge(_ remote: [LinkedSourceEntry]) {
        for r in remote {
            if let l = records[r.id], l.updated >= r.updated { continue }
            records[r.id] = r
        }
        records = Self.byID(Self.pruned(Array(records.values)))
        persist()
    }

    private func changed() {
        persist()
        NotificationCenter.default.post(name: .streamSyncDirty, object: nil)   // Drive backup
    }

    private static func byID(_ list: [LinkedSourceEntry]) -> [String: LinkedSourceEntry] {
        Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.updated >= b.updated ? a : b })
    }

    private static func pruned(_ list: [LinkedSourceEntry]) -> [LinkedSourceEntry] {
        let cutoff = Date().addingTimeInterval(-180 * 24 * 60 * 60)
        return list.filter { !($0.removed && $0.updated < cutoff) }
    }

    private func persist() {
        store.save(Array(records.values), .linkedSources)
    }
}

// MARK: - Picker sheet

/// Search every add-on (type the title in ITS language, e.g. Arabic) and pick the same show.
struct LinkedSourcePickerSheet: View {
    @Environment(StreamingHub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    let item: CatalogItem
    /// Where the search starts (the loaded detail's name).
    let title: String

    @State private var query: String
    @State private var results: [CatalogItem] = []
    @State private var isSearching = false
    @State private var searched = false
    @State private var scope: Scope = .all
    @State private var counts: [String: Int] = [:]   // CatalogItem.id -> sources (-1: couldn't be counted)
    @State private var counting: Set<String> = []

    private enum Scope: String, CaseIterable { case all = "All", same = "Same add-on", other = "Other add-ons" }

    init(item: CatalogItem, title: String) {
        self.item = item
        self.title = title
        _query = State(initialValue: title)
    }

    private var current: LinkedSourceEntry? { hub.links.link(for: item.id) }

    var body: some View {
        ZStack {
            AppHeaderTheme.backgroundView()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if let current { currentCard(current) }
                    searchField
                    Text("Type the title the other add-on uses (Arabic for Qrmzi / Qesset), then pick the same show. Entries of this title's own add-on are listed too: an add-on with several catalogs can list one show more than once with different sources. Each row shows its add-on, catalog and id; tap Count to see how many sources it has. Its sources are added to this title's Sources list; episodes are matched by position, aligned to the end when the other add-on has fewer.")
                        .font(.system(size: 12))
                        .foregroundColor(BS.tertiary)
                        .padding(.horizontal, 4)
                    scopeChips
                    resultsList
                }
                .padding(16)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
        }
        .preferredColorScheme(.dark)
        .task { await runSearch() }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                AppHeaderTheme.eyebrowText("LINKED SOURCE · BETA")
                Text(item.name)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(2)
            }
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(BS.secondary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(BS.cardFill))
                    .overlay(Circle().stroke(BS.cardStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    private func currentCard(_ link: LinkedSourceEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "link")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(BS.link)
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text("Linked to \(link.name)")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(2)
                Text([link.addonName, link.catalogName].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12))
                    .foregroundColor(BS.tertiary)
            }
            Spacer(minLength: 8)
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                hub.unlinkSource(item.id)
                dismiss()
            } label: {
                Text("Unlink")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(BS.red)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(BS.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(BS.tertiary)
            TextField("", text: $query, prompt: Text("Title in the other add-on's language").foregroundColor(BS.tertiary))
                .foregroundColor(.white)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { Task { await runSearch() } }
            if isSearching { ProgressView().tint(.white) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(BS.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
    }

    @ViewBuilder private var scopeChips: some View {
        if results.contains(where: { $0.addonID == item.addonID }) && results.contains(where: { $0.addonID != item.addonID }) {
            HStack(spacing: 8) {
                ForEach(Scope.allCases, id: \.self) { s in
                    ChipButton(title: s.rawValue, isSelected: scope == s) { scope = s }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var shownResults: [CatalogItem] {
        switch scope {
        case .all: return results
        case .same: return results.filter { $0.addonID == item.addonID }
        case .other: return results.filter { $0.addonID != item.addonID }
        }
    }

    @ViewBuilder private var resultsList: some View {
        if isSearching && results.isEmpty {
            ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 20)
        } else if results.isEmpty && searched {
            Text("Nothing found in your other add-ons. Try the title as that add-on writes it.")
                .font(.system(size: 13))
                .foregroundColor(BS.tertiary)
        } else {
            BSCard {
                ForEach(Array(shownResults.enumerated()), id: \.element.id) { index, result in
                    if index > 0 { BSDivider() }
                    row(result)
                }
            }
        }
    }

    private func row(_ result: CatalogItem) -> some View {
        let selected = current.map { $0.itemID == result.itemID && $0.addonID == result.addonID } ?? false
        let line = [result.addonName, result.catalogName, result.type.capitalized].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 0) {
            Button { choose(result) } label: {
                HStack(spacing: 12) {
                    PosterImage(url: hub.posters.url(for: result.id) ?? result.poster, title: result.name)
                        .frame(width: 44, height: 66)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(result.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(line)
                            .font(.system(size: 12))
                            .foregroundColor(BS.tertiary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(result.itemID)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(BS.tertiary.opacity(0.8))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundColor(BS.link)
                    }
                }
                .padding(10)
                .contentShape(Rectangle())
            }
            .buttonStyle(BSRowButtonStyle())
            countControl(result)
        }
    }

    /// Asks the title's own add-on how many streams its first episode has, so look-alike entries can be told apart.
    @ViewBuilder private func countControl(_ result: CatalogItem) -> some View {
        Group {
            if counting.contains(result.id) {
                ProgressView().tint(.white)
            } else if let n = counts[result.id], n >= 0 {
                Text(n == 1 ? "1 source" : "\(n) sources")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundColor(n == 0 ? BS.red : BS.link)
            } else {
                Button { Task { await count(result) } } label: {
                    Text(counts[result.id] == nil ? "Count" : "Retry")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(minWidth: 58)
        .padding(.trailing, 10)
    }

    private func count(_ result: CatalogItem) async {
        guard !counting.contains(result.id) else { return }
        counting.insert(result.id)
        let n = await hub.client.sourceCount(for: result)
        counting.remove(result.id)
        counts[result.id] = n ?? -1
    }

    // MARK: Actions

    private func runSearch() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2 else { return }
        isSearching = true
        let found = await hub.client.search(text, mergeAcrossAddons: false)
        guard !Task.isCancelled else { return }
        // Everything except the title itself. Other entries of its own add-on stay: with several catalogs the same
        // show can be listed more than once, with different sources.
        results = found.filter { $0.id != item.id }
        scope = .all
        isSearching = false
        searched = true
    }

    private func choose(_ result: CatalogItem) {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        hub.links.set(result, for: item.id)
        dismiss()
    }
}
