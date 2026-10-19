//
//  DiscoverModel.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//  DiscoverModel.swift
//  Home rails (one per browsable catalog) and debounced cross-addon search.
//

import SwiftUI

@MainActor
@Observable
final class DiscoverModel {
    struct Row: Identifiable {
        let ref: CatalogRef
        var items: [CatalogItem]
        var isLoading: Bool
        var id: String { ref.id }
    }

    private(set) var rows: [Row] = []
    private(set) var didLoad = false
    private let client: QrmziClient
    @ObservationIgnored private var generation = 0

    init(client: QrmziClient = .shared) { self.client = client }

    /// Keeps add-on order but caps each add-on's share, so a few catalog-heavy add-ons
    /// can't push every other add-on off the home screen.
    private static func balanced(_ refs: [CatalogRef], perAddon: Int, total: Int) -> [CatalogRef] {
        var counts: [String: Int] = [:]
        var out: [CatalogRef] = []
        for ref in refs {
            guard counts[ref.addonID, default: 0] < perAddon else { continue }
            counts[ref.addonID, default: 0] += 1
            out.append(ref)
            if out.count >= total { break }
        }
        return out
    }

    func load(force: Bool = false) async {
        if !force, didLoad { return }
        generation += 1
        let gen = generation
        let refs = Self.balanced(await client.catalogs(), perAddon: 4, total: 40)
        guard gen == generation, !Task.isCancelled else { return }
        rows = refs.map { Row(ref: $0, items: [], isLoading: true) }
        didLoad = true

        let client = self.client
        await withTaskGroup(of: (String, [CatalogItem]).self) { group in
            // At most 6 catalogs in flight; each finished one starts the next.
            var pending = refs.makeIterator()
            for _ in 0..<6 {
                guard let ref = pending.next() else { break }
                group.addTask { (ref.id, (try? await client.items(in: ref)) ?? []) }
            }
            for await (id, items) in group {
                if let ref = pending.next() {
                    group.addTask { (ref.id, (try? await client.items(in: ref)) ?? []) }
                }
                guard gen == generation, !Task.isCancelled,
                      let i = rows.firstIndex(where: { $0.id == id }) else { continue }
                var seen = Set<String>()
                rows[i].items = items.filter { seen.insert($0.id).inserted }
                rows[i].isLoading = false
            }
        }
        if Task.isCancelled {   // e.g. a detail screen was pushed mid-load: reload when we come back
            if gen == generation { didLoad = false }
            return
        }
        guard gen == generation else { return }
        rows.removeAll { $0.items.isEmpty }
    }
}

@MainActor
@Observable
final class SearchModel {
    var query = "" { didSet { schedule() } }
    private(set) var results: [CatalogItem] = []
    private(set) var isSearching = false

    private let client: QrmziClient
    @ObservationIgnored private var task: Task<Void, Never>?

    init(client: QrmziClient = .shared) { self.client = client }

    var isActive: Bool { query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 }

    private func schedule() {
        task?.cancel()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2 else {
            results = []
            isSearching = false
            return
        }
        isSearching = true
        let client = self.client
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let found = await client.search(text)
            guard !Task.isCancelled else { return }
            self?.results = found
            self?.isSearching = false
        }
    }
}
