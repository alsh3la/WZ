//
//  TVCalendarView.swift
//  Grim
//
//  "TV Calendar": a full screen (pushed, not a sheet) that lists the air times of your favorite TV shows.
//  Data comes straight from TVMaze (api.tvmaze.com): lookup by IMDb id (else search by name), then
//  /shows/{id}?embed=episodes. Times are converted from TVMaze's airstamp to the device's time zone.
//
//  Opened from My Library through `TVCalendarRoute` (see PrivateLibraryView.swift).
//

import SwiftUI

// MARK: - Route

struct TVCalendarRoute: Hashable {}

// MARK: - Model

struct TVCalEntry: Identifiable, Hashable, Sendable {
    let id: String
    let item: CatalogItem
    let showName: String
    let network: String?
    let season: Int
    let number: Int
    let title: String
    let runtime: Int?
    /// Exact air moment. nil when TVMaze has no air time yet ("TBA").
    let date: Date?
    /// Start of the local day the episode airs on.
    let day: Date
}

struct TVCalGroup: Identifiable {
    let day: Date
    let items: [TVCalEntry]
    var id: Date { day }
}

@MainActor
@Observable
final class TVCalModel {
    private(set) var entries: [TVCalEntry] = []
    private(set) var isLoading = false
    private(set) var loaded = 0
    private(set) var total = 0
    private(set) var failed: [String] = []
    private(set) var didLoad = false
    @ObservationIgnored private var loadedKey = ""

    func load(favorites: [FavoriteEntry], force: Bool = false) async {
        let shows = favorites.filter(\.isShow)
        let key = shows.map(\.id).sorted().joined(separator: ",")
        guard !isLoading else { return }
        if didLoad, !force, key == loadedKey { return }

        isLoading = true
        // Unstructured on purpose: pull-to-refresh cancels its own task when the view re-renders, which used to
        // cancel every TVMaze request and wipe the list. This keeps running to the end.
        await Task { await self.run(shows: shows, key: key, force: force) }.value
    }

    /// TVMaze id through the app's own TVMazeStore: the TVMaze pin (Customizer > TVMaze), else the pinned / add-on
    /// IMDb id, else TheTVDB, else a title search. Same match the title page uses. nil: fall back to the plain lookup.
    static func tvmazeID(for item: CatalogItem) async -> Int? {
        let tv = TVMazeStore.shared
        return await tv.resolveShowID(tv.query(showKey: item.itemID, title: item.name))
    }

    private func run(shows: [FavoriteEntry], key: String, force: Bool) async {
        loaded = 0
        total = shows.count
        failed = []
        var collected: [TVCalEntry] = []
        let jobs = shows.map { (item: $0.catalogItem, imdb: TMDBStore.shared.imdbOverride(for: $0.itemID) ?? OMDBStore.parseIMDbID($0.itemID)) }

        await withTaskGroup(of: (String, [TVCalEntry]?).self) { group in
            // TVMaze allows ~20 calls / 10 s: keep 3 shows in flight.
            var pending = jobs.makeIterator()
            for _ in 0..<3 {
                guard let j = pending.next() else { break }
                group.addTask {
                    let id = await TVCalModel.tvmazeID(for: j.item)
                    return (j.item.name, await TVCalAPI.shared.entries(for: j.item, tvmazeID: id, imdb: j.imdb, force: force))
                }
            }
            for await (name, result) in group {
                if let j = pending.next() {
                    group.addTask {
                    let id = await TVCalModel.tvmazeID(for: j.item)
                    return (j.item.name, await TVCalAPI.shared.entries(for: j.item, tvmazeID: id, imdb: j.imdb, force: force))
                }
                }
                loaded += 1
                if let result { collected += result } else { failed.append(name) }
            }
        }

        // Everything failed (offline / rate limited): keep what is on screen instead of wiping it.
        if !(collected.isEmpty && !failed.isEmpty && !entries.isEmpty) {
            entries = collected.sorted {
                let a = $0.date ?? $0.day, b = $1.date ?? $1.day
                return a != b ? a < b : $0.showName < $1.showName
            }
        }
        loadedKey = failed.count == total ? "" : key   // a total failure is retried next time
        didLoad = true
        isLoading = false
    }
}

// MARK: - TVMaze

private struct TVCalShowDTO: Decodable {
    struct Channel: Decodable { let name: String? }
    struct Embedded: Decodable { let episodes: [Ep]? }
    struct Ep: Decodable {
        let id: Int
        let name: String?
        let season: Int
        let number: Int?
        let airdate: String?
        let airtime: String?
        let airstamp: String?
        let runtime: Int?
    }
    let id: Int
    let name: String?
    let network: Channel?
    let webChannel: Channel?
    let _embedded: Embedded?
}

actor TVCalAPI {
    static let shared = TVCalAPI()
    private static let idsKey = "grim.tvCalendar.showIDs.v2"

    private var ids: [String: Int]
    private var cache: [Int: (stamp: Date, show: TVCalShowDTO)] = [:]
    private let session: URLSession

    private init() {
        ids = (UserDefaults.standard.dictionary(forKey: Self.idsKey) as? [String: Int]) ?? [:]
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        session = URLSession(configuration: cfg)
    }

    /// Episodes from a week ago to 90 days ahead. nil: the show couldn't be found / loaded.
    func entries(for item: CatalogItem, tvmazeID: Int?, imdb: String?, force: Bool) async -> [TVCalEntry]? {
        let resolved: Int?
        if let tvmazeID { resolved = tvmazeID } else { resolved = await showID(name: item.name, imdb: imdb) }
        guard let id = resolved else { return nil }

        let show: TVCalShowDTO
        if !force, let hit = cache[id], Date().timeIntervalSince(hit.stamp) < 1800 {
            show = hit.show
        } else {
            guard let url = URL(string: "https://api.tvmaze.com/shows/\(id)?embed=episodes") else { return nil }
            let fetched: TVCalShowDTO? = await get(url)
            guard let fetched else { return nil }
            cache[id] = (Date(), fetched)
            show = fetched
        }

        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let from = cal.date(byAdding: .day, value: -8, to: today) ?? today
        let to = cal.date(byAdding: .day, value: 90, to: today) ?? today
        let iso = ISO8601DateFormatter()
        let dayFmt = DateFormatter()
        dayFmt.locale = Locale(identifier: "en_US_POSIX")
        dayFmt.dateFormat = "yyyy-MM-dd"
        let network = show.network?.name ?? show.webChannel?.name

        var out: [TVCalEntry] = []
        for e in show._embedded?.episodes ?? [] {
            guard let number = e.number else { continue }   // specials have no number
            let hasTime = !(e.airtime ?? "").isEmpty
            let stamp: Date? = hasTime ? e.airstamp.flatMap { iso.date(from: $0) } : nil
            let day: Date
            if let stamp {
                day = cal.startOfDay(for: stamp)
            } else if let d = e.airdate, let parsed = dayFmt.date(from: d) {
                day = cal.startOfDay(for: parsed)
            } else {
                continue
            }
            guard day >= from, day <= to else { continue }
            out.append(TVCalEntry(id: "\(item.id)|\(e.id)", item: item, showName: item.name, network: network,
                                  season: e.season, number: number, title: e.name ?? "",
                                  runtime: e.runtime, date: stamp, day: day))
        }
        return out
    }

    private func showID(name: String, imdb: String?) async -> Int? {
        let key = imdb ?? "q|" + name.lowercased()
        if let id = ids[key] { return id }

        var found: Int?
        if let imdb, let url = URL(string: "https://api.tvmaze.com/lookup/shows?imdb=\(imdb)") {
            let s: TVCalShowDTO? = await get(url)
            found = s?.id
        }
        if found == nil, var c = URLComponents(string: "https://api.tvmaze.com/singlesearch/shows") {
            c.queryItems = [URLQueryItem(name: "q", value: name)]
            if let url = c.url {
                let s: TVCalShowDTO? = await get(url)
                found = s?.id
            }
        }
        if let found {
            ids[key] = found
            UserDefaults.standard.set(ids, forKey: Self.idsKey)
        }
        return found
    }

    private func get<T: Decodable>(_ url: URL) async -> T? {
        for _ in 0..<3 {
            guard let (data, resp) = try? await session.data(from: url),
                  let http = resp as? HTTPURLResponse else { return nil }
            if http.statusCode == 429 {   // rate limited: wait and retry
                try? await Task.sleep(for: .seconds(1.5))
                continue
            }
            guard (200..<300).contains(http.statusCode) else { return nil }
            return try? JSONDecoder().decode(T.self, from: data)
        }
        return nil
    }
}

// MARK: - View

struct TVCalendarView: View {
    @Environment(StreamingHub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @Environment(\.streamBottomInset) private var bottomInset   // floating tab bar height
    @State private var model = TVCalModel()
    @State private var range: Range = .upcoming

    private enum Range { case upcoming, recent }

    private var shows: [FavoriteEntry] { hub.favorites.entries.filter(\.isShow) }
    private var showKey: String { shows.map(\.id).sorted().joined(separator: ",") }

    var body: some View {
        BSScreen(
            eyebrow: "LIBRARY · TV SHOWS",
            title: "TV Calendar",
            onBack: { dismiss() }
        ) {
            if shows.isEmpty {
                BSEmpty(symbol: "calendar", text: "Add TV shows to your favorites to see when they air.")
            } else {
                rangeChips
                content
                Text("Air times come from TVMaze and are shown in your time zone. Only your favorite TV shows are listed. Pull down to refresh.")
                    .font(.system(size: 12))
                    .foregroundColor(BS.tertiary)
                    .padding(.horizontal, 4)
            }
            Color.clear.frame(height: bottomInset)   // last row scrolls clear of the tab bar
        }
        .swipeBack()
        .task(id: showKey) { await model.load(favorites: hub.favorites.entries) }
        .refreshable { await model.load(favorites: hub.favorites.entries, force: true) }
    }

    // MARK: Pieces

    private var rangeChips: some View {
        HStack(spacing: 8) {
            ChipButton(title: "Upcoming", isSelected: range == .upcoming) { range = .upcoming }
            ChipButton(title: "Last 7 Days", isSelected: range == .recent) { range = .recent }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var content: some View {
        if model.isLoading && model.entries.isEmpty {
            VStack(spacing: 10) {
                ProgressView().tint(.white)
                Text("Loading \(min(model.loaded + 1, max(model.total, 1))) of \(model.total)…")
                    .font(.system(size: 12))
                    .foregroundColor(BS.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 30)
        } else {
            let list = groups
            if list.isEmpty {
                BSEmpty(symbol: "calendar.badge.clock",
                        text: range == .upcoming ? "Nothing scheduled in the next 90 days." : "Nothing aired in the last 7 days.")
            } else {
                ForEach(list) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(dayTitle(group.day).uppercased())
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(1.2)
                            .foregroundColor(Calendar.current.isDateInToday(group.day) ? BS.link : BS.tertiary)
                            .padding(.horizontal, 4)
                        BSCard {
                            ForEach(Array(group.items.enumerated()), id: \.element.id) { index, entry in
                                if index > 0 { BSDivider() }
                                row(entry)
                            }
                        }
                    }
                }
            }
            if !model.failed.isEmpty {
                Text((model.failed.count == model.total ? "Couldn't load from TVMaze: " : "Not found on TVMaze: ")
                     + model.failed.sorted().joined(separator: ", "))
                    .font(.system(size: 12))
                    .foregroundColor(BS.tertiary)
                    .padding(.horizontal, 4)
            }
        }
    }

    private func row(_ e: TVCalEntry) -> some View {
        NavigationLink(value: e.item) {
            HStack(spacing: 12) {
                Text(e.date.map { $0.formatted(date: .omitted, time: .shortened) } ?? "TBA")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundColor(e.date == nil ? BS.tertiary : BS.link)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: 66)
                PosterImage(url: hub.posters.url(for: e.item.id) ?? e.item.poster, title: e.showName)
                    .frame(width: 40, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(e.showName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(meta(e))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(BS.secondary)
                        .lineLimit(1)
                    if !e.title.isEmpty {
                        Text(e.title)   // own line: it can be Arabic, and mixing it with Latin text scrambles the order
                            .font(.system(size: 12))
                            .foregroundColor(BS.tertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(BS.tertiary)
            }
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(BSRowButtonStyle())
    }

    private func meta(_ e: TVCalEntry) -> String {
        var bits = ["S\(e.season) · E\(e.number)"]
        if let n = e.network, !n.isEmpty { bits.append(n) }
        if let r = e.runtime, r > 0 { bits.append("\(r)m") }
        return bits.joined(separator: " · ")
    }

    // MARK: Data

    private var groups: [TVCalGroup] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let recentStart = cal.date(byAdding: .day, value: -7, to: today) ?? today
        let upcoming = range == .upcoming
        let filtered = model.entries.filter {
            upcoming ? $0.day >= today : ($0.day < today && $0.day >= recentStart)
        }
        let byDay = Dictionary(grouping: filtered, by: \.day)
        let days = byDay.keys.sorted { upcoming ? $0 < $1 : $0 > $1 }
        return days.map { day in
            let items = (byDay[day] ?? []).sorted {
                let a = $0.date ?? $0.day, b = $1.date ?? $1.day
                return a != b ? a < b : $0.showName < $1.showName
            }
            return TVCalGroup(day: day, items: items)
        }
    }

    private func dayTitle(_ d: Date) -> String {
        let cal = Calendar.current
        let date = d.formatted(.dateTime.day().month(.abbreviated))
        if cal.isDateInToday(d) { return "Today · \(date)" }
        if cal.isDateInTomorrow(d) { return "Tomorrow · \(date)" }
        if cal.isDateInYesterday(d) { return "Yesterday · \(date)" }
        return d.formatted(.dateTime.weekday(.wide)) + " · " + date
    }
}
