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
        var error: String? = nil   // set when the catalog request failed (items may be a saved copy)
        var id: String { ref.id }
    }

    private(set) var rows: [Row] = []
    private(set) var didLoad = false
    private(set) var unreachable: [String] = []   // enabled add-ons whose manifest didn't load
    @ObservationIgnored private var refreshSettled = false
    private let client: QrmziClient
    @ObservationIgnored private var generation = 0

    init(client: QrmziClient = .shared) { self.client = client }

    /// Progressive: each add-on's rails appear (shimmering) the moment ITS manifest answers, and each rail fills as
    /// its catalog answers. A slow or dead add-on only delays its own rails. Rails come out in add-on order.
    func load(force: Bool = false) async {
        if !force, didLoad { return }
        defer { refreshSettled = true }
        generation += 1
        let gen = generation
        unreachable = []
        var sortKey: [String: Int] = [:]   // row id -> add-on position * 1000 + catalog position
        var started = false

        for await event in await client.discoverStream(bypassCache: force) {   // force (pull-to-refresh) skips the 10-min cache
            guard gen == generation, !Task.isCancelled else { break }
            switch event {
            case let .rows(order, refs):
                if !started {   // first answer replaces whatever was shown (old rails stay until then on a refresh)
                    started = true
                    rows = []
                    didLoad = true
                }
                for (j, ref) in refs.enumerated() {
                    sortKey[ref.id] = order * 1000 + j
                    rows.append(Row(ref: ref, items: [], isLoading: true))
                }
                rows.sort { (sortKey[$0.id] ?? 0) < (sortKey[$1.id] ?? 0) }
            case let .stale(refID, items):
                // Last run's items: shown right away (no shimmer, since CatalogRail only shimmers an EMPTY loading rail).
                guard let i = rows.firstIndex(where: { $0.id == refID }), rows[i].items.isEmpty else { continue }
                var seen = Set<String>()
                rows[i].items = items.filter { seen.insert($0.id).inserted }
            case let .items(refID, items):
                guard let i = rows.firstIndex(where: { $0.id == refID }) else { continue }
                var seen = Set<String>()
                let unique = items.filter { seen.insert($0.id).inserted }
                if unique.isEmpty {
                    rows.remove(at: i)   // genuinely empty (the add-on answered with nothing): drop the rail
                } else {
                    rows[i].items = unique
                    rows[i].isLoading = false
                    rows[i].error = nil
                    refreshSettled = true   // first real content: pull-to-refresh can let go
                }
            case let .failed(refID, message):
                guard let i = rows.firstIndex(where: { $0.id == refID }) else { continue }
                rows[i].isLoading = false
                rows[i].error = message   // empty rail -> error card with Retry; saved copy -> small "Saved copy" chip
            case let .offline(name):
                if !unreachable.contains(name) { unreachable.append(name) }
            }
        }
        if Task.isCancelled {   // e.g. a detail screen was pushed mid-load: reload when we come back
            if gen == generation { didLoad = false }
            return
        }
        guard gen == generation else { return }
        if !started {   // no add-on answered with a browsable catalog
            rows = []
            didLoad = true
        }
    }

    /// Pull-to-refresh: starts a forced load and returns once the first rail has content (or after 8s),
    /// so the spinner doesn't wait for the slowest add-on. The load itself keeps going.
    func refresh() async {
        refreshSettled = false
        let loading = Task { await load(force: true) }
        for _ in 0..<80 {
            if refreshSettled { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        _ = loading
    }

    /// Re-fetches one failed rail, bypassing the cache.
    func retry(_ id: String) async {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[i].error = nil
        rows[i].isLoading = true
        let ref = rows[i].ref
        do {
            let items = try await client.items(in: ref, bypassCache: true)
            guard let j = rows.firstIndex(where: { $0.id == id }) else { return }
            var seen = Set<String>()
            let unique = items.filter { seen.insert($0.id).inserted }
            if unique.isEmpty { rows.remove(at: j) }
            else { rows[j].items = unique; rows[j].isLoading = false; rows[j].error = nil }
        } catch {
            guard let j = rows.firstIndex(where: { $0.id == id }) else { return }
            rows[j].isLoading = false
            rows[j].error = QrmziClient.describe(error)
        }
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
            // Results appear as each add-on answers (re-merged and re-ranked every time).
            var buckets: [(order: Int, items: [CatalogItem])] = []
            for await bucket in await client.searchBatches(text) {
                guard !Task.isCancelled else { return }
                buckets.append(bucket)
                self?.results = QrmziClient.mergeResults(buckets, query: text, mergeAcrossAddons: true)
            }
            guard !Task.isCancelled else { return }
            if buckets.isEmpty { self?.results = [] }
            self?.isSearching = false
        }
    }
}
