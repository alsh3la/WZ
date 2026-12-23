//
//  PosterFinder.swift
//  Grim
//
//  Cards keep the poster link they were saved with. That link can be missing (titles that came from Trakt) or dead
//  (the add-on moved its images), while the title page gets a fresh one. This remembers the fresh link for the
//  cards, and asks the add-on for it when a card has nothing to show.
//

import Foundation
import Observation

@MainActor
@Observable
final class PosterFinder {
    static let shared = PosterFinder()

    /// CatalogItem.id -> the poster link the add-on last gave on the title's page.
    private var links: [String: String]

    @ObservationIgnored private var running: [String: Task<URL?, Never>] = [:]
    @ObservationIgnored private var askedAt: [String: Date] = [:]
    @ObservationIgnored private var active = 0
    private static let maxActive = 3                     // a rail of bare cards must not flood the add-on
    private static let askAgainAfter: TimeInterval = 5 * 60
    private static let maxLinks = 1500
    private static let key = "grim.posters.fresh.v1"

    private init() {
        links = (UserDefaults.standard.dictionary(forKey: Self.key) as? [String: String]) ?? [:]
    }

    func known(_ id: String) -> URL? { links[id].flatMap { URL(string: $0) } }

    func learn(_ url: URL?, for id: String) {
        guard let url, links[id] != url.absoluteString else { return }
        if links.count >= Self.maxLinks { links.removeAll() }   // only a cache: it fills again
        links[id] = url.absoluteString
        UserDefaults.standard.set(links, forKey: Self.key)
    }

    /// Asks the title's add-on for its poster. Cards of the same title share one request, and a title that has no
    /// poster isn't asked about again for a few minutes.
    func find(_ item: CatalogItem) async -> URL? {
        if let task = running[item.id] { return await task.value }
        if let at = askedAt[item.id], Date().timeIntervalSince(at) < Self.askAgainAfter { return nil }
        askedAt[item.id] = Date()
        let task = Task { () -> URL? in
            while active >= Self.maxActive { try? await Task.sleep(for: .milliseconds(150)) }
            active += 1
            defer { active -= 1; running[item.id] = nil }
            let url = (try? await QrmziClient.shared.detail(for: item))?.poster
            learn(url, for: item.id)
            return url
        }
        running[item.id] = task
        return await task.value
    }
}
