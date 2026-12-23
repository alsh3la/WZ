//
//  TVCalendarView.swift
//  Grim
//
//  "TV Calendar": a full screen (pushed, not a sheet) that lists the air times of your favorite TV shows.
//  Source (picker on the screen, "grim.tvCalendar.source"):
//    • Auto (default): both, merged per episode (TVCalMerge). Trakt's time wins, except when TVMaze has the
//      episode more than a day EARLIER: that is a streaming drop Trakt lists at the later TV slot
//      (e.g. Dexter: Resurrection, Paramount+ on Friday vs Showtime on Sunday). Shows only one source
//      has come from that source.
//    • Trakt: api.trakt.tv, public endpoints with the client ID (no sign-in). first_aired is UTC.
//    • TVMaze: api.tvmaze.com, lookup by IMDb id (else search by name), then /shows/{id}?embed=episodes.
//  Times are shown in the device's time zone.
//  Per show: long-press a row › "Air Times For This Show" pins Auto / Trakt / TVMaze for that show only
//  (TVCalShowSource, keyed by the add-on item id; also followed by Discover's rail and upcoming episode rows).
//
//  Opened from My Library and from Discover's "Airing This Week" rail through `TVCalendarRoute`.
//  TVCalModel.shared is used by both, so the rail and the screen share one load.
//

import SwiftUI

// MARK: - Route

struct TVCalendarRoute: Hashable {}

// MARK: - Source

enum TVCalSource: String, CaseIterable, Identifiable {
    case auto, trakt, tvmaze
    static let storageKey = "grim.tvCalendar.source"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "Auto"
        case .trakt: return "Trakt"
        case .tvmaze: return "TVMaze"
        }
    }
    /// The saved choice; TVMaze when Trakt has no client ID.
    @MainActor static var current: TVCalSource {
        guard TraktConfig.isConfigured else { return .tvmaze }
        return TVCalSource(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .auto
    }

    /// The show's own pin, else the screen-wide choice. TVMaze when Trakt has no client ID.
    @MainActor static func effective(for itemID: String) -> TVCalSource {
        guard TraktConfig.isConfigured else { return .tvmaze }
        return TVCalShowSource.source(for: itemID) ?? current
    }
}

/// Per-show source pins: [item id: TVCalSource raw value], saved as a JSON string so views can watch it
/// with @AppStorage. Not synced (a display preference for this device).
enum TVCalShowSource {
    static let storageKey = "grim.tvCalendar.showSources"

    static var raw: String { UserDefaults.standard.string(forKey: storageKey) ?? "" }

    static func all() -> [String: String] {
        guard let data = raw.data(using: .utf8),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return map
    }

    static func source(for itemID: String) -> TVCalSource? {
        all()[itemID].flatMap(TVCalSource.init(rawValue:))
    }

    /// nil removes the pin (the screen-wide choice applies again).
    static func set(_ source: TVCalSource?, for itemID: String) {
        var map = all()
        map[itemID] = source?.rawValue
        let text = (try? JSONEncoder().encode(map)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        UserDefaults.standard.set(map.isEmpty ? "" : text, forKey: storageKey)
    }
}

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
    /// One model for the TV Calendar screen and Discover's rail.
    static let shared = TVCalModel()

    private(set) var entries: [TVCalEntry] = []
    private(set) var isLoading = false
    private(set) var loaded = 0
    private(set) var total = 0
    private(set) var failed: [String] = []
    private(set) var didLoad = false
    @ObservationIgnored private var loadedKey = ""

    func load(favorites: [FavoriteEntry], force: Bool = false) async {
        let shows = favorites.filter(\.isShow)
        let source = TVCalSource.current
        let key = source.rawValue + "|" + TVCalShowSource.raw + "|" + shows.map(\.id).sorted().joined(separator: ",")
        guard !isLoading else { return }
        if didLoad, !force, key == loadedKey { return }

        isLoading = true
        // Unstructured on purpose: pull-to-refresh cancels its own task when the view re-renders, which used to
        // cancel every TVMaze request and wipe the list. This keeps running to the end.
        await Task { await self.run(shows: shows, key: key, source: source, force: force) }.value
    }

    /// TVMaze id through the app's own TVMazeStore: the TVMaze pin (Customizer > TVMaze), else the pinned / add-on
    /// IMDb id, else TheTVDB, else a title search. Same match the title page uses. nil: fall back to the plain lookup.
    static func tvmazeID(for item: CatalogItem) async -> Int? {
        let tv = TVMazeStore.shared
        return await tv.resolveShowID(tv.query(showKey: item.itemID, title: item.name))
    }

    /// One show's entries from the chosen source. Auto: both sources merged per episode (TVCalMerge).
    /// nil: not found anywhere.
    static func entries(for item: CatalogItem, imdb: String?, source: TVCalSource, force: Bool) async -> [TVCalEntry]? {
        switch source {
        case .trakt:
            guard let schedule = await TraktAirAPI.shared.schedule(title: item.name, imdb: imdb, force: force) else { return nil }
            return traktEntries(item: item, schedule: schedule)
        case .tvmaze:
            let id = await tvmazeID(for: item)
            return await TVCalAPI.shared.entries(for: item, tvmazeID: id, imdb: imdb, force: force)
        case .auto:
            let trakt = await TraktAirAPI.shared.schedule(title: item.name, imdb: imdb, force: force)
                .map { traktEntries(item: item, schedule: $0) }
            let id = await tvmazeID(for: item)
            let tvmaze = await TVCalAPI.shared.entries(for: item, tvmazeID: id, imdb: imdb, force: force)
            return TVCalMerge.merge(trakt: trakt, tvmaze: tvmaze)
        }
    }

    /// Trakt episodes inside the same window as TVMaze's (a week ago to 90 days ahead).
    static func traktEntries(item: CatalogItem, schedule: TraktAirSchedule) -> [TVCalEntry] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let from = cal.date(byAdding: .day, value: -8, to: today) ?? today
        let to = cal.date(byAdding: .day, value: 90, to: today) ?? today
        return schedule.episodes.compactMap { e in
            guard e.season > 0, let aired = e.firstAired else { return nil }   // specials / unscheduled
            let day = cal.startOfDay(for: aired)
            guard day >= from, day <= to else { return nil }
            return TVCalEntry(id: "\(item.id)|trakt|\(e.season)x\(e.number)", item: item, showName: item.name,
                              network: schedule.network, season: e.season, number: e.number,
                              title: e.title ?? "", runtime: e.runtime ?? schedule.runtime, date: aired, day: day)
        }
    }

    private func run(shows: [FavoriteEntry], key: String, source: TVCalSource, force: Bool) async {
        loaded = 0
        total = shows.count
        failed = []
        var collected: [TVCalEntry] = []
        let jobs = shows.map { (item: $0.catalogItem,
                                imdb: TMDBStore.shared.imdbOverride(for: $0.itemID) ?? OMDBStore.parseIMDbID($0.itemID),
                                source: TVCalSource.effective(for: $0.itemID)) }   // a show's pin beats `source`

        await withTaskGroup(of: (String, [TVCalEntry]?).self) { group in
            // TVMaze allows ~20 calls / 10 s: keep 3 shows in flight.
            var pending = jobs.makeIterator()
            for _ in 0..<3 {
                guard let j = pending.next() else { break }
                group.addTask {
                    (j.item.name, await TVCalModel.entries(for: j.item, imdb: j.imdb, source: j.source, force: force))
                }
            }
            for await (name, result) in group {
                if let j = pending.next() {
                    group.addTask {
                    (j.item.name, await TVCalModel.entries(for: j.item, imdb: j.imdb, source: j.source, force: force))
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

// MARK: - Merge (Auto)

enum TVCalMerge {
    /// Trakt lists this episode clearly later than TVMaze: more than 24 h after TVMaze's air moment, or more than
    /// 48 h after the start of TVMaze's day when TVMaze has a date only. A plain time-zone shift (a US evening
    /// show landing on the next morning here) stays under both limits, so Trakt's exact time is kept for those.
    static func traktIsLate(_ trakt: Date, tvmaze: TVCalEntry) -> Bool {
        if let d = tvmaze.date { return trakt.timeIntervalSince(d) > 24 * 3600 }
        return trakt.timeIntervalSince(tvmaze.day) > 48 * 3600
    }

    /// Per season + episode: Trakt's entry, unless `traktIsLate`, then TVMaze's date with gaps filled from Trakt.
    static func merge(trakt: [TVCalEntry]?, tvmaze: [TVCalEntry]?) -> [TVCalEntry]? {
        guard trakt != nil || tvmaze != nil else { return nil }
        func key(_ e: TVCalEntry) -> String { "\(e.season)|\(e.number)" }
        var out: [String: TVCalEntry] = [:]
        for e in tvmaze ?? [] { out[key(e)] = e }
        for t in trakt ?? [] {
            guard let m = out[key(t)], let td = t.date, traktIsLate(td, tvmaze: m) else {
                out[key(t)] = t
                continue
            }
            out[key(t)] = TVCalEntry(id: m.id, item: m.item, showName: m.showName, network: m.network ?? t.network,
                                     season: m.season, number: m.number, title: m.title.isEmpty ? t.title : m.title,
                                     runtime: m.runtime ?? t.runtime, date: m.date, day: m.day)
        }
        return Array(out.values)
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
    @State private var model = TVCalModel.shared
    @State private var range: Range = .upcoming
    @AppStorage(TVCalSource.storageKey) private var sourceRaw = TVCalSource.auto.rawValue
    @AppStorage(TVCalShowSource.storageKey) private var pinsRaw = ""

    private var source: TVCalSource { _ = sourceRaw; return TVCalSource.current }

    private enum Range { case upcoming, recent }

    private var shows: [FavoriteEntry] { hub.favorites.entries.filter(\.isShow) }
    private var showKey: String { sourceRaw + "|" + pinsRaw + "|" + shows.map(\.id).sorted().joined(separator: ",") }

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
                Text(footer)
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
            if TraktConfig.isConfigured { sourceMenu }
        }
    }

    private var sourceMenu: some View {
        Menu {
            Picker("Air Times From", selection: $sourceRaw) {
                ForEach(TVCalSource.allCases) { Text($0.title).tag($0.rawValue) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(source.title)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(BS.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(BS.cardFill))
            .overlay(Capsule().stroke(BS.cardStroke, lineWidth: 1))
        }
        .accessibilityLabel("Air times from \(source.title)")
    }

    private var footer: String {
        let from: String
        switch source {
        case .auto: from = "Trakt and TVMaze (the earlier release wins)"
        case .trakt: from = "Trakt"
        case .tvmaze: from = "TVMaze"
        }
        return "Air times come from \(from) and are shown in your time zone. Press and hold a show to pick its source. Only your favorite TV shows are listed. Pull down to refresh."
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
                Text((model.failed.count == model.total ? "Couldn't load: " : "Not found: ")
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
                PosterImage(url: hub.posters.url(for: e.item.id) ?? e.item.poster, title: e.showName, item: e.item)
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
        .contextMenu { if TraktConfig.isConfigured { sourceMenu(for: e) } }
    }

    /// Long-press › pin where this show's air times come from.
    @ViewBuilder private func sourceMenu(for e: TVCalEntry) -> some View {
        let _ = pinsRaw   // re-read after a change
        let pinned = TVCalShowSource.source(for: e.item.itemID)
        Section("Air Times For \(e.showName)") {
            Button {
                TVCalShowSource.set(nil, for: e.item.itemID)
            } label: {
                if pinned == nil { Label("Calendar Setting (\(source.title))", systemImage: "checkmark") }
                else { Text("Calendar Setting (\(source.title))") }
            }
            ForEach(TVCalSource.allCases) { option in
                Button {
                    TVCalShowSource.set(option, for: e.item.itemID)
                } label: {
                    if pinned == option { Label("Always \(option.title)", systemImage: "checkmark") }
                    else { Text("Always \(option.title)") }
                }
            }
        }
    }

    private func meta(_ e: TVCalEntry) -> String {
        var bits = ["S\(e.season) · E\(e.number)"]
        if let n = e.network, !n.isEmpty { bits.append(n) }
        if let r = e.runtime, r > 0 { bits.append("\(r)m") }
        if let pin = TVCalShowSource.source(for: e.item.itemID), TraktConfig.isConfigured { bits.append(pin.title) }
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

// MARK: - Discover rail

/// "Airing This Week" on Discover: favorite shows' episodes from now to 7 days ahead. Hidden when empty.
/// Shares TVCalModel.shared with the TV Calendar screen; "See All" opens it.
struct TVCalUpcomingRail: View {
    @Environment(StreamingHub.self) private var hub
    @AppStorage(TVCalSource.storageKey) private var sourceRaw = TVCalSource.auto.rawValue
    @AppStorage(TVCalShowSource.storageKey) private var pinsRaw = ""
    @State private var model = TVCalModel.shared

    private var shows: [FavoriteEntry] { hub.favorites.entries.filter(\.isShow) }
    private var loadKey: String { sourceRaw + "|" + pinsRaw + "|" + shows.map(\.id).sorted().joined(separator: ",") }

    private var upcoming: [TVCalEntry] {
        let now = Date()
        let cal = Calendar.current
        let end = cal.date(byAdding: .day, value: 7, to: cal.startOfDay(for: now)) ?? now
        let list = model.entries.filter { e in
            if let d = e.date { return d >= now.addingTimeInterval(-3600) && d < end }   // kept for an hour after it starts
            return e.day >= cal.startOfDay(for: now) && e.day < end
        }
        return Array(list.prefix(15))
    }

    var body: some View {
        let list = upcoming
        Group {
            if !list.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Airing This Week")
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                        Spacer()
                        NavigationLink(value: TVCalendarRoute()) {
                            Text("See All").font(.system(size: 14, weight: .semibold)).foregroundColor(BS.link)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(list) { card($0) }
                        }
                        .padding(.horizontal, 16)
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
        .task(id: loadKey) {
            guard !shows.isEmpty else { return }
            await model.load(favorites: hub.favorites.entries)
        }
    }

    private func card(_ e: TVCalEntry) -> some View {
        NavigationLink(value: e.item) {
            VStack(alignment: .leading, spacing: 4) {
                PosterImage(url: hub.posters.url(for: e.item.id) ?? e.item.poster, title: e.showName, item: e.item)
                    .frame(width: 104, height: 156)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
                Text(e.date.map { TraktAirText.short($0) } ?? e.day.formatted(.dateTime.weekday(.abbreviated)) + " · TBA")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundColor(BS.link)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(e.showName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text("S\(e.season) · E\(e.number)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(BS.tertiary)
            }
            .frame(width: 104, alignment: .leading)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}
