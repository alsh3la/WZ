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

    func load(force: Bool = false) async {
        if !force, didLoad { return }
        generation += 1
        let gen = generation
        let refs = Array(await client.catalogs().prefix(14))
        guard gen == generation, !Task.isCancelled else { return }
        rows = refs.map { Row(ref: $0, items: [], isLoading: true) }
        didLoad = true

        let client = self.client
        await withTaskGroup(of: (String, [CatalogItem]).self) { group in
            for ref in refs {
                group.addTask { (ref.id, (try? await client.items(in: ref)) ?? []) }
            }
            for await (id, items) in group {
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
