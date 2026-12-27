//
//  CarLink.swift
//  Menu tab: Car.
//
//  Sends covers, lyrics and songs to Bluetooth+ on the car's Android unit, over this iPhone's hotspot or a
//  shared Wi-Fi network. The sound itself stays on Bluetooth, which can't carry pictures or files.
//
//  The car side is CarServer.java in alsh3la/AndroidCar:
//    GET  /hello                  -> {"app":"Bluetooth+"}
//    POST /pair?code=123456       -> {"token":"…"}   (the code is on the car's Setup page)
//    GET  /songs                  -> [{"name":"a.mp3","size":123}]
//    PUT  /songs?name=…           song file
//    PUT  /cover?title=…&artist=… JPEG
//    PUT  /lyrics?title=…&artist=… text, with times if there are any
//    GET  /orders?title=…&artist=… waits, then {"do":"seek","ms":61000}, {"do":"play","id":"…"},
//                                  {"do":"library"}, {"do":"route","to":"…","name":"…"} or {}.
//                                  battery=83 and charging=1 go along. "car":[lat,lon,meters] says where it is.
//    PUT  /library                [{"i":"id","t":"title","a":"artist"}]
//    PUT  /videos?name=….mp4      for the idle screen
//    GET  /movies                 -> {"free":bytes,"videos":[{"id":"…","name":"…","size":1,"mine":true}],"now":{…}}
//                                 every video on the car's USB stick. "mine" came from an iPhone.
//    PUT  /movies?name=….mp4      a video to watch, and DELETE /movies?id=… removes one that came from an iPhone
//    POST /watch?id=…             plays one, once; do=toggle, stop, back or ahead steers it
//    GET  /watch                  -> {"now":{"id":"…","name":"…","at":ms,"length":ms,"playing":true}} or {}
//    GET  /files?at=drive/folder, GET, PUT and DELETE /file, POST /folder, POST /rename
//                                 the files on the car's USB stick (CarFiles.swift)
//    POST /open?url=…             opens a web page on the car
//    POST /navigate?to=…&name=…   shows the way to an address, "latitude,longitude" or a map link;
//                                 as=home or as=work saves the place there instead
//                                 Answers {"route":"…","name":"…"} when this iPhone has to find the way.
//                                 saved=home or saved=work goes to the car's own place, 409 without one
//    POST /turn?in=…&street=…&arrive=…&angle=…&kind=turn  the next turn (CarRoute.swift); {"stop":true} ends it
//    GET  /lists                  -> ["playlist"], and POST /play?list=… plays one
//    GET  /clip, PUT /clip        the copied text
//    PUT  /today                  the weather and the next appointments, for the welcome screen
//    GET  /startsound             -> {"name":"…"}, PUT /startsound?name=… and DELETE  (CarStartSound.swift)
//    PUT  /wallpaper              JPEG, and POST /wallpaper?off=1 removes it
//    POST /location?lat=…&lon=…&acc=…&speed=…&course=…&alt=…
//                                 the location for the car's map app, 409 until Android allows it
//  Everything after pairing carries "Authorization: Bearer <token>".
//

import AVFoundation
import Combine
import CoreLocation
import MapKit
import MediaPlayer
import Network
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Link

@MainActor
final class CarLink: ObservableObject {
    static let shared = CarLink()

    enum Status: Equatable {
        case idle, searching, notFound
        /// The car answers, but wants the code first.
        case needsCode
        case connected
    }

    struct Sending: Equatable {
        var title: String
        var number: Int
        var count: Int
        var fraction: Double
    }

    struct CarVideo: Identifiable, Equatable {
        let id: String
        let name: String
        let size: Int64
        /// Came from an iPhone, so it can be deleted from here.
        let mine: Bool
    }

    /// The video on the car's screen.
    struct Watching: Equatable {
        let id: String
        let name: String
        let at: Double
        let length: Double
        let playing: Bool
    }

    /// An answer from the car that isn't "OK".
    struct Refused: Error { let status: Int }

    nonisolated static let port = 8787
    nonisolated static let serviceType = "_btplus._tcp"
    /// What Bluetooth+ plays.
    nonisolated static let playable: Set<String> = ["mp3", "m4a", "aac", "wav", "flac"]

    @Published private(set) var status: Status = .idle
    @Published private(set) var sending: Sending?
    @Published private(set) var onCar: [String: Int64] = [:]
    /// Nil until the car has told.
    @Published private(set) var videos: [CarVideo]?
    @Published private(set) var freeOnCar: Int64 = 0
    @Published private(set) var watching: Watching?
    @Published var message: String?
    @Published var followsMusic: Bool {
        didSet {
            UserDefaults.standard.set(followsMusic, forKey: Keys.follows)
            follow()
        }
    }

    /// This iPhone's location for the map app on the car. It goes to the paired car only.
    @Published var sharesLocation: Bool {
        didSet {
            UserDefaults.standard.set(sharesLocation, forKey: Keys.location)
            shareLocation()
        }
    }
    @Published private(set) var locationNote: String?

    /// The next appointments for the welcome screen on the car. The weather goes there anyway.
    @Published private(set) var sharesCalendar: Bool {
        didSet { UserDefaults.standard.set(sharesCalendar, forKey: Keys.calendar) }
    }
    private var lastToday = Date.distantPast

    /// Songs of the Music app, whose cover and timeline then work on the car too.
    @Published private(set) var followsAppleMusic: Bool {
        didSet { UserDefaults.standard.set(followsAppleMusic, forKey: Keys.appleMusic) }
    }
    private var appleMusicChanges: Set<AnyCancellable> = []

    /// Pictures of contacts, for the car's screen when they call.
    @Published private(set) var sharesFaces: Bool {
        didSet { UserDefaults.standard.set(sharesFaces, forKey: Keys.faces) }
    }
    @Published private(set) var facesNote: String?
    /// Stays true until the car has confirmed that they are gone.
    private var facesOnCar: Bool {
        get { UserDefaults.standard.bool(forKey: Keys.facesOnCar) }
        set { UserDefaults.standard.set(newValue, forKey: Keys.facesOnCar) }
    }
    private var facesTask: Task<Void, Never>?
    private var lastFaces = Date.distantPast

    private enum Keys {
        static let host = "CarLink.host"
        static let token = "CarLink.token"
        static let follows = "CarLink.followsMusic"
        static let location = "CarLink.sharesLocation"
        static let parked = "CarLink.parked"
        static let calendar = "CarLink.sharesCalendar"
        static let faces = "CarLink.sharesFaces"
        static let appleMusic = "CarLink.followsAppleMusic"
        static let facesOnCar = "CarLink.facesOnCar"
        static let lists = "CarLink.lists"
    }

    /// Where the car was when it last answered. It stays on this iPhone.
    struct Parked: Codable, Equatable {
        var latitude: Double
        var longitude: Double
        var date: Date

        /// The way there on foot, in Google Maps if it's installed.
        var walk: URL {
            URL(string: String(format: "https://www.google.com/maps/dir/?api=1&destination=%.6f,%.6f&travelmode=walking",
                               locale: Locale(identifier: "en_US_POSIX"), latitude, longitude))!
        }
    }

    @Published private(set) var parked: Parked? {
        didSet { UserDefaults.standard.set(parked.flatMap { try? JSONEncoder().encode($0) }, forKey: Keys.parked) }
    }

    /// The car's playlists, as Siri offers them.
    nonisolated static var knownLists: [String] { UserDefaults.standard.stringArray(forKey: "CarLink.lists") ?? [] }

    private(set) var host: String? {
        didSet { UserDefaults.standard.set(host, forKey: Keys.host) }
    }
    private var token: String? {
        didSet { UserDefaults.standard.set(token, forKey: Keys.token) }
    }
    var isPaired: Bool { token != nil }

    private let session: URLSession
    private var browser: NWBrowser?
    private var searchTask: Task<Void, Never>?
    private var sendTask: Task<Void, Never>?
    private var followTask: Task<Void, Never>?
    private var locationTask: Task<Void, Never>?
    private let phoneLocation = PhoneLocation()
    private var foreground: AnyCancellable?
    private var current: Playing?
    /// What the car already has, so a repeated song isn't sent again.
    private var sentCovers: Set<String> = []
    private var sentLyrics: Set<String> = []
    private var lastSearch = Date.distantPast
    private var files: [URL: (name: String, size: Int64)] = [:]

    private init() {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.waitsForConnectivity = false
        c.connectionProxyDictionary = [:]     // the car is never behind a proxy
        session = URLSession(configuration: c)
        host = UserDefaults.standard.string(forKey: Keys.host)
        token = UserDefaults.standard.string(forKey: Keys.token)
        followsMusic = UserDefaults.standard.object(forKey: Keys.follows) as? Bool ?? true
        sharesLocation = UserDefaults.standard.bool(forKey: Keys.location)
        sharesCalendar = UserDefaults.standard.bool(forKey: Keys.calendar)
        sharesFaces = UserDefaults.standard.bool(forKey: Keys.faces)
        followsAppleMusic = UserDefaults.standard.bool(forKey: Keys.appleMusic)
        parked = UserDefaults.standard.data(forKey: Keys.parked).flatMap { try? JSONDecoder().decode(Parked.self, from: $0) }
        UIDevice.current.isBatteryMonitoringEnabled = true
        // iOS suspends Grim in the background while nothing plays, so the link starts again here.
        foreground = NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated {
                self?.start()
                CarRoute.shared.resume()
            } }
    }

    // MARK: Finding the car

    func search() {
        guard searchTask == nil else { return }
        if status != .connected { status = .searching }
        message = nil
        searchTask = Task { [weak self] in
            await self?.find()
            if !Task.isCancelled { self?.searchTask = nil }
        }
    }

    /// An address typed by hand, as shown on the car's Setup page.
    func use(address: String) {
        let typed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard IPv4Address(typed) != nil else {
            message = "That isn't an address. It looks like 172.20.10.3."
            return
        }
        searchTask?.cancel()
        stopBrowsing()
        status = .searching
        message = nil
        searchTask = Task { [weak self] in
            guard let self else { return }
            if await self.answers(typed) {
                await self.reached(typed)
            } else {
                self.status = .notFound
                self.message = "Nothing answered at \(typed)."
            }
            self.searchTask = nil
        }
    }

    private func find() async {
        if let host, await answers(host) { return await reached(host) }
        startBrowsing()
        defer { stopBrowsing() }
        // A hotspot gives its guests 172.20.10.2 to .14, so these are asked directly as well.
        // When the car makes the network itself, it is that network's own address.
        let hotspot = (2...14).map { "172.20.10.\($0)" } + Self.gateways()
        for _ in 0..<3 {
            let found = await firstAnswering(announced + hotspot)
            if Task.isCancelled { return }
            if let found { return await reached(found) }
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return }
        }
        status = .notFound
    }

    /// This iPhone's addresses on its Wi-Fi and on its own hotspot.
    private nonisolated static func nearby() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var all: [String] = []
        var next = head
        while let i = next {
            defer { next = i.pointee.ifa_next }
            guard let address = i.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: i.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            all.append(String(cString: text))
        }
        return all
    }

    /// The first address of each network that this iPhone is on.
    private nonisolated static func gateways() -> [String] {
        nearby().compactMap { own in
            let parts = own.split(separator: ".")
            guard parts.count == 4, own.hasPrefix("192.168.") || own.hasPrefix("10.") else { return nil }
            return parts.prefix(3).joined(separator: ".") + ".1"
        }
    }

    private func firstAnswering(_ hosts: [String]) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            for h in Set(hosts) { group.addTask { await self.answers(h) ? h : nil } }
            for await h in group {
                if let h {
                    group.cancelAll()
                    return h
                }
            }
            return nil
        }
    }

    private func answers(_ host: String) async -> Bool {
        guard var r = request("GET", "/hello", host: host) else { return false }
        r.timeoutInterval = 2.5
        guard let (data, _) = try? await session.data(for: r),
              let hello = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return hello["app"] as? String == "Bluetooth+"
    }

    private func reached(_ found: String) async {
        host = found
        guard isPaired else { status = .needsCode; return }
        await refreshSongs()
    }

    // MARK: Bonjour

    private var announced: [String] = []

    private func startBrowsing() {
        announced = []
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let hosts = results.compactMap { r -> String? in
                guard case .bonjour(let txt) = r.metadata, let h = txt["host"], IPv4Address(h) != nil else { return nil }
                return h
            }
            MainActor.assumeIsolated { self?.announced = hosts }
        }
        b.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                if case .waiting(.dns(let code)) = state, code == -65570 {   // kDNSServiceErr_PolicyDenied
                    self?.message = "Allow Local Network access for Grim in Settings › Privacy & Security › Local Network."
                }
            }
        }
        b.start(queue: .main)
        browser = b
    }

    private func stopBrowsing() {
        browser?.cancel()
        browser = nil
    }

    // MARK: Pairing

    func pair(code: String) async {
        let digits = code.filter(\.isNumber)
        guard digits.count == 6 else {
            message = "The code has 6 digits."
            return
        }
        do {
            let data = try await send("POST", "/pair", ["code": digits])
            guard let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let t = answer["token"] as? String else { throw URLError(.cannotParseResponse) }
            token = t
            message = nil
            await refreshSongs()
            if current == nil { current = MusicPlayerEngine.shared.current.map(Playing.track) }
            follow()
            shareLocation()
        } catch let r as Refused where r.status == 403 {
            message = "Wrong code. Check the car's Setup page, because the code can change."
        } catch {
            lost(error)
        }
    }

    func forget() {
        sendTask?.cancel()
        followTask?.cancel()
        facesTask?.cancel()
        facesNote = nil
        lastFaces = .distantPast
        CarRoute.shared.stop()
        stopLocation()
        parked = nil
        token = nil
        host = nil
        onCar = [:]
        sentCovers = []
        sentLyrics = []
        message = nil
        status = .idle
    }

    // MARK: The song that plays

    /// A song of the Music tab, one from Sources, or one of the Music app.
    enum Playing: Equatable {
        case track(MusicTrack)
        case source(EngineTrack)
        case appleMusic(title: String, artist: String)

        var title: String {
            switch self {
            case .track(let t): return t.title
            case .source(let t): return t.title
            case .appleMusic(let title, _): return title
            }
        }
        var artist: String {
            switch self {
            case .track(let t): return t.artist
            case .source(let t): return t.subtitle ?? ""
            case .appleMusic(_, let artist): return artist
            }
        }
        var query: [String: String] { ["title": title, "artist": artist] }
    }

    /// Called by both players when a song starts.
    func playing(_ song: Playing) {
        current = song
        follow()
    }

    func followAppleMusic(_ on: Bool) {
        guard on else {
            followsAppleMusic = false
            appleMusicChanges = []
            MPMusicPlayerController.systemMusicPlayer.endGeneratingPlaybackNotifications()
            if case .appleMusic? = current {
                current = nil
                follow()
            }
            return
        }
        MPMediaLibrary.requestAuthorization { status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.followsAppleMusic = status == .authorized
                if status == .authorized {
                    self.watchAppleMusic()
                } else {
                    self.message = "Allow Media & Apple Music for Grim in the Settings app."
                }
            }
        }
    }

    private func watchAppleMusic() {
        guard followsAppleMusic, MPMediaLibrary.authorizationStatus() == .authorized else { return }
        if appleMusicChanges.isEmpty {
            MPMusicPlayerController.systemMusicPlayer.beginGeneratingPlaybackNotifications()
            for name in [Notification.Name.MPMusicPlayerControllerNowPlayingItemDidChange, .MPMusicPlayerControllerPlaybackStateDidChange] {
                NotificationCenter.default.publisher(for: name)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] _ in MainActor.assumeIsolated { self?.checkAppleMusic() } }
                    .store(in: &appleMusicChanges)
            }
        }
        checkAppleMusic()
    }

    private func checkAppleMusic() {
        let player = MPMusicPlayerController.systemMusicPlayer
        guard player.playbackState == .playing, let song = Self.appleMusicSong(), song != current else { return }
        playing(song)
    }

    private static func appleMusicSong() -> Playing? {
        guard let item = MPMusicPlayerController.systemMusicPlayer.nowPlayingItem,
              let title = item.title, !title.isEmpty else { return nil }
        return .appleMusic(title: title, artist: item.artist ?? "")
    }

    /// Connects to a paired car when Grim opens, so its songs can be chosen there.
    func start() {
        follow()
        watchAppleMusic()
        if locationTask == nil { shareLocation() }
    }

    private func follow() {
        followTask?.cancel()
        guard followsMusic, isPaired else { return }
        let song = current
        followTask = Task { [weak self] in await self?.show(song) }
    }

    /// Gives the car the cover and the lyrics, and then waits for what is done there.
    private func show(_ song: Playing?) async {
        guard await waitForCar() else { return }
        guard let song else { return await takeOrders(nil) }
        let key = song.title + "\n" + song.artist
        do {
            if !sentCovers.contains(key), let image = await cover(of: song), let jpeg = await Self.jpeg(image) {
                _ = try await send("PUT", "/cover", song.query, body: jpeg)
                sentCovers.insert(key)
            }
            if !sentLyrics.contains(key), case .track(let t) = song,
               let lyrics = await MusicLyricsStore.shared.lyrics(for: t.url) {
                _ = try await send("PUT", "/lyrics", song.query, body: Data(Self.text(lyrics).utf8))
                sentLyrics.insert(key)
            }
        } catch let r as Refused {
            if r.status == 401 { return unpaired() }
        } catch {
            // The timeline below can still work.
        }
        await takeOrders(song)
    }

    private func reachable() async -> Bool {
        if let host, await answers(host) { return await isBack() }
        // The car may have a new address. Away from the car this must not search at every song.
        guard !Task.isCancelled, !Self.nearby().isEmpty, lastSearch.timeIntervalSinceNow < -60 else { return false }
        lastSearch = Date()
        await find()
        return status == .connected
    }

    /// The car answered at its old address. The page still says that it was lost, if it was.
    private func isBack() async -> Bool {
        if isPaired, status == .notFound { await refreshSongs() }
        return true
    }

    /// Asks again and again, less often with time, until the car is there or another song plays.
    private func waitForCar() async -> Bool {
        var pause = 10.0
        while !Task.isCancelled {
            if await reachable() { return !Task.isCancelled }
            try? await Task.sleep(for: .seconds(pause))
            pause = min(pause * 1.5, 60)
        }
        return false
    }

    /// Like `reachable()`, but for something the person just asked for, so it always searches.
    func connect() async -> Bool {
        if let host, await answers(host) { return await isBack() }
        lastSearch = Date()
        await find()
        return status == .connected
    }

    /// The car answers when the person moves the song there, or with nothing after a while.
    private func takeOrders(_ song: Playing?) async {
        var query = song?.query ?? [:]
        // iOS doesn't send the names of Sources songs over Bluetooth, so the car shows this one.
        if case .source? = song { query["told"] = "1" }
        var failures = 0
        while !Task.isCancelled, isCurrent(song) {
            if lastToday.timeIntervalSinceNow < -900 { await sendToday() }
            if lastFaces.timeIntervalSinceNow < -6 * 3600 { sendFaces() }
            if CarPlaylistStore.shared.isDue { Task { await CarPlaylistStore.shared.sync() } }
            let level = UIDevice.current.batteryLevel, state = UIDevice.current.batteryState
            query["battery"] = level < 0 ? nil : String(Int((level * 100).rounded()))
            query["charging"] = state == .charging || state == .full ? "1" : nil
            do {
                let data = try await send("GET", "/orders", query, timeout: 30)
                failures = 0
                guard !Task.isCancelled, isCurrent(song) else { return }
                let order = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
                if let place = order["car"] as? [NSNumber], place.count > 1 {
                    parked = Parked(latitude: place[0].doubleValue, longitude: place[1].doubleValue, date: Date())
                }
                switch order["do"] as? String {
                case "seek":
                    guard let ms = order["ms"] as? NSNumber else { break }
                    switch song {
                    case .track?: MusicPlayerEngine.shared.seek(to: ms.doubleValue / 1000)
                    case .source?: MediaEnginePlaybackRegistry.shared.seek(to: ms.doubleValue / 1000)
                    case .appleMusic?:
                        // The next song may have begun since the car asked.
                        if Self.appleMusicSong() == song {
                            MPMusicPlayerController.systemMusicPlayer.currentPlaybackTime = ms.doubleValue / 1000
                        }
                    case nil: break
                    }
                case "play":
                    if let id = order["id"] as? String { play(id) }
                case "library":
                    try await sendLibrary()
                case "route":
                    if let to = order["to"] as? String { CarRoute.shared.start(to: to, name: order["name"] as? String ?? "") }
                default: break
                }
            } catch let r as Refused {
                if r.status == 401 { unpaired() }
                return      // also an older Bluetooth+, which doesn't know this request
            } catch {
                failures += 1
                lastToday = .distantPast     // the car may start again before the next one is due
                // Without GPS in the car, this iPhone knows where the engine went off.
                if failures == 1, !Task.isCancelled, (parked?.date.timeIntervalSinceNow ?? -.infinity) < -60,
                   let l = phoneLocation.latest, l.horizontalAccuracy >= 0, l.horizontalAccuracy < 50, l.timestamp.timeIntervalSinceNow > -60 {
                    parked = Parked(latitude: l.coordinate.latitude, longitude: l.coordinate.longitude, date: Date())
                }
                try? await Task.sleep(for: .seconds(4))
                // It is gone for longer, or it came back with another address.
                if failures >= 3 {
                    guard await waitForCar() else { return }
                    failures = 0
                }
            }
        }
    }

    // MARK: Grim's songs on the car

    /// The place of a song in Grim's files. The folder of the app itself changes with updates.
    private static func id(_ url: URL) -> String {
        let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
    }

    private func sendLibrary() async throws {
        if MusicLibrary.shared.tracks.isEmpty { await MusicLibrary.shared.reload() }
        let list = MusicLibrary.shared.tracks.map { ["i": Self.id($0.url), "t": $0.title, "a": $0.artist] }
        let body = try JSONSerialization.data(withJSONObject: list)
        _ = try await send("PUT", "/library", [:], body: body)
    }

    private func play(_ id: String) {
        let all = MusicLibrary.shared.tracks
        guard let track = all.first(where: { Self.id($0.url) == id }) else { return }
        MusicPlayerEngine.shared.play(track, in: all)
    }

    private func isCurrent(_ song: Playing?) -> Bool {
        switch song {
        case nil: return current == nil
        case .track(let t)?: return MusicPlayerEngine.shared.current?.id == t.id
        // The page needs a moment to load a new song, and the state is empty until then.
        case .source(let t)?: return EnginePlayerState.shared.currentTrack.map { $0 == t } ?? (current == song)
        case .appleMusic?: return current == song
        }
    }

    private func cover(of song: Playing) async -> UIImage? {
        switch song {
        case .track(let t):
            return await MusicArtworkStore.shared.image(for: t.url)
        case .source(let t):
            guard let url = (t.highResArtworkUrl ?? t.lowResArtworkUrl).flatMap(URL.init(string:)),
                  let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
            return UIImage(data: data)
        case .appleMusic:
            guard Self.appleMusicSong() == song else { return nil }
            return MPMusicPlayerController.systemMusicPlayer.nowPlayingItem?.artwork?.image(at: CGSize(width: 800, height: 800))
        }
    }

    /// The text of an .lrc file.
    private static func text(_ lyrics: TrackLyrics) -> String {
        lyrics.lines.map { line in
            guard let t = line.time else { return line.text }
            let hundredths = Int((t * 100).rounded())
            return String(format: "[%02d:%02d.%02d]", hundredths / 6000, hundredths / 100 % 60, hundredths % 100) + line.text
        }.joined(separator: "\n")
    }

    private nonisolated static func jpeg(_ image: UIImage) async -> Data? {
        await Task.detached(priority: .utility) {
            let side: CGFloat = 800
            let scale = min(1, side / max(image.size.width, image.size.height, 1))
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
        }.value
    }

    // MARK: Songs

    /// The name a song gets on the car. A USB stick doesn't take every character.
    nonisolated static func carName(_ url: URL) -> String {
        let ext = url.pathExtension
        let bad = CharacterSet(charactersIn: "\\/:*?\"<>|").union(.controlCharacters)
        var base = url.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping
            .components(separatedBy: bad).joined(separator: "_")
            .trimmingCharacters(in: .whitespaces)
        while base.utf16.count > 110 { base.removeLast() }
        return base + "." + ext
    }

    nonisolated static func size(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// The list asks this for every song at each step of a transfer, so files are looked at once.
    func isOnCar(_ track: MusicTrack) -> Bool {
        let mine: (name: String, size: Int64)
        if let known = files[track.url] {
            mine = known
        } else {
            mine = (Self.carName(track.url), Self.size(track.url))
            files[track.url] = mine
        }
        return onCar[mine.name] == mine.size
    }

    func refreshSongs() async {
        do {
            let data = try await send("GET", "/songs", [:])
            let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
            var all: [String: Int64] = [:]
            for s in list {
                if let n = s["name"] as? String, let size = s["size"] as? NSNumber { all[n] = size.int64Value }
            }
            files = [:]
            onCar = all
            status = .connected
            await refreshLists()
            // Edits made away from the car go over now.
            Task { await CarPlaylistStore.shared.sync() }
        } catch let r as Refused where r.status == 401 {
            unpaired()
        } catch {
            lost(error)
        }
    }

    /// Siri needs to know the names before they are said.
    private func refreshLists() async {
        guard let data = try? await send("GET", "/lists", [:]),
              let names = try? JSONSerialization.jsonObject(with: data) as? [String], names != Self.knownLists else { return }
        UserDefaults.standard.set(names, forKey: Keys.lists)
        ThunderShortcuts.updateAppShortcutParameters()
    }

    func sendSongs(_ tracks: [MusicTrack]) {
        guard sendTask == nil, !tracks.isEmpty else { return }
        message = nil
        sendTask = Task { [weak self] in
            await self?.sendAll(tracks)
            self?.sending = nil
            self?.sendTask = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    func stopSending() { sendTask?.cancel() }

    private func sendAll(_ tracks: [MusicTrack]) async {
        UIApplication.shared.isIdleTimerDisabled = true     // iOS stops the transfer when the screen locks
        var sent = 0, refused = 0
        for (i, track) in tracks.enumerated() {
            if Task.isCancelled { break }
            sending = Sending(title: track.title, number: i + 1, count: tracks.count, fraction: 0)
            let name = Self.carName(track.url)
            do {
                try await upload(track.url, to: "/songs", name: name, number: i + 1)
                onCar[name] = Self.size(track.url)
                sent += 1
            } catch let r as Refused {
                switch r.status {
                case 401: unpaired(); return
                case 507: message = "The car has no room for more songs. \(sent) sent."; return
                default: refused += 1     // this file only
                }
            } catch {
                if Task.isCancelled { break }
                lost(error)
                return
            }
        }
        message = "\(sent) \(sent == 1 ? "song" : "songs") sent."
            + (refused > 0 ? " The car refused \(refused)." : "")
    }

    // MARK: Videos and links

    /// Sends a video for the idle screen, made small enough for the car's processor.
    // MARK: Files on the car's USB

    /// Sends files into a folder on the car. The names that are already there have been asked about before.
    func sendFiles(_ files: [URL], to folder: String, replacing: Bool) {
        guard sendTask == nil, !files.isEmpty else { return }
        message = nil
        sending = Sending(title: files[0].lastPathComponent, number: 1, count: files.count, fraction: 0)
        sendTask = Task { [weak self] in
            UIApplication.shared.isIdleTimerDisabled = true
            await self?.sendEach(files, to: folder, replacing: replacing)
            self?.sending = nil
            self?.sendTask = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private func sendEach(_ files: [URL], to folder: String, replacing: Bool) async {
        var sent = 0, failed: [String] = []
        for (i, file) in files.enumerated() {
            if Task.isCancelled { break }
            let name = file.lastPathComponent
            sending = Sending(title: name, number: i + 1, count: files.count, fraction: 0)
            let opened = file.startAccessingSecurityScopedResource()
            defer { if opened { file.stopAccessingSecurityScopedResource() } }
            guard await Self.isHere(file) else { failed.append(name); continue }
            do {
                try await upload(file, to: "/file", name: name, number: i + 1,
                                 extra: ["at": folder].merging(replacing ? ["replace": "1"] : [:]) { $1 })
                sent += 1
            } catch let r as Refused {
                switch r.status {
                case 401, 404, 423, 507: message = refusal(r); return
                default: failed.append(name)
                }
            } catch {
                if !Task.isCancelled { lost(error) }
                return
            }
        }
        message = "\(sent) \(sent == 1 ? "file" : "files") sent." + (failed.isEmpty ? "" : " Not sent: " + failed.joined(separator: ", "))
    }

    /// What an answer about the stick means for the person.
    func refusal(_ r: Refused) -> String {
        switch r.status {
        case 401: unpaired(); return "The car doesn't know this iPhone anymore. Enter the code again."
        case 404: return "That isn't on the car's USB anymore, or Bluetooth+ on the car needs an update."
        case 403: return "Android doesn't allow that there."
        case 409: return "That name is already taken."
        case 423: return "Tap Allow on the car's screen, then try again. The car asks this once for each stick."
        case 507: return "The car's USB has no room for that."
        default: return "The car couldn't do that."
        }
    }

    /// Copies a file from the car into a temporary folder of this iPhone.
    func fetchFile(at place: String, name: String) async throws -> URL {
        guard let r = request("GET", "/file", ["at": place], timeout: 60) else { throw URLError(.badURL) }
        let (temporary, response) = try await session.download(for: r)
        try Self.check(response)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("car-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        try FileManager.default.moveItem(at: temporary, to: file)
        return file
    }

    /// Puts a changed file back in its place on the car. The car keeps the old one until the new one has arrived whole.
    func putFile(_ file: URL, at place: String) async throws {
        let parts = place.split(separator: "/").map(String.init)
        guard parts.count > 1, let name = parts.last,
              let r = request("PUT", "/file", ["at": parts.dropLast().joined(separator: "/"), "name": name, "replace": "1"], timeout: 120)
        else { throw URLError(.badURL) }
        let (_, response) = try await session.upload(for: r, fromFile: file)
        try Self.check(response)
    }

    enum VideoSource {
        case photos(PhotosPickerItem)
        case file(URL)
    }

    /// Sends a video to the car, either to watch now or for the idle screen.
    func sendVideo(_ source: VideoSource, toWatch: Bool) {
        guard sendTask == nil else { return }
        message = nil
        sending = Sending(title: "Preparing the video…", number: 1, count: 1, fraction: 0)
        sendTask = Task { [weak self] in
            UIApplication.shared.isIdleTimerDisabled = true
            switch source {
            case .photos(let item):
                if let movie = try? await item.loadTransferable(type: PickedMovie.self) {
                    await self?.convertAndSend(movie.url, toWatch: toWatch)
                    try? FileManager.default.removeItem(at: movie.url.deletingLastPathComponent())
                } else {
                    self?.message = "That video couldn't be read."
                }
            case .file(let url):
                let opened = url.startAccessingSecurityScopedResource()
                if await Self.isHere(url) {
                    await self?.convertAndSend(url, toWatch: toWatch)
                } else {
                    self?.message = "That video couldn't be read."
                }
                if opened { url.stopAccessingSecurityScopedResource() }
            }
            self?.sending = nil
            self?.sendTask = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    /// Waits until iCloud has downloaded the file, if it is there.
    private nonisolated static func isHere(_ url: URL) async -> Bool {
        await Task.detached {
            var problem: NSError?
            var readable = false
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &problem) {
                readable = FileManager.default.isReadableFile(atPath: $0.path)
            }
            return problem == nil && readable
        }.value
    }

    private func convertAndSend(_ movie: URL, toWatch: Bool) async {
        let small = FileManager.default.temporaryDirectory.appendingPathComponent("car-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: small) }
        var file = movie
        let ready = toWatch ? await Self.playsOnCar(movie) : false
        if !ready {
            // H.264 at 720p: iPhone videos are often HEVC, which the car's unit may not play.
            guard let export = AVAssetExportSession(asset: AVURLAsset(url: movie), presetName: AVAssetExportPreset1280x720) else {
                message = "That video couldn't be converted."
                return
            }
            do {
                try await export.export(to: small, as: .mp4)
            } catch {
                if !Task.isCancelled { message = "That video couldn't be converted." }
                return
            }
            file = small
        }
        guard !Task.isCancelled else { return }
        let name = Self.carName(movie.deletingPathExtension().appendingPathExtension("mp4"))
        sending = Sending(title: name, number: 1, count: 1, fraction: 0)
        do {
            try await upload(file, to: toWatch ? "/movies" : "/videos", name: name, number: 1)
            guard toWatch else {
                message = "The video is on the car. Turn on Idle video in Setup there."
                return
            }
            await refreshVideos()
            let title = (name as NSString).deletingPathExtension
            if let new = videos?.first(where: { $0.mine && $0.name == title }) {
                await watch(new)
            } else {
                message = "The video is on the car."
            }
        } catch let r as Refused {
            if r.status == 401 { return unpaired() }
            message = r.status == 507 ? "The car has no room for this video."
                : r.status == 404 ? "Update Bluetooth+ on the car first." : "The car refused this video."
        } catch {
            if !Task.isCancelled { lost(error) }
        }
    }

    /// An H.264 file of 1080p or less can go as it is, which saves the time of converting it.
    private nonisolated static func playsOnCar(_ url: URL) async -> Bool {
        guard ["mp4", "m4v"].contains(url.pathExtension.lowercased()),
              let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
              let (size, formats) = try? await track.load(.naturalSize, .formatDescriptions), !formats.isEmpty else { return false }
        return max(size.width, size.height) <= 1920 && min(size.width, size.height) <= 1088
            && formats.allSatisfy { CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_H264 }
    }

    // MARK: Watching on the car

    func refreshVideos() async {
        await askAboutVideos {
            // The car reads its whole stick for this.
            let data = try await self.send("GET", "/movies", [:], timeout: 60)
            let all = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            self.freeOnCar = (all["free"] as? NSNumber)?.int64Value ?? 0
            self.videos = (all["videos"] as? [[String: Any]] ?? []).compactMap { v in
                guard let id = v["id"] as? String, let name = v["name"] as? String else { return nil }
                return CarVideo(id: id, name: name, size: (v["size"] as? NSNumber)?.int64Value ?? 0, mine: v["mine"] as? Bool ?? false)
            }
            self.watching = Self.watching(in: all)
        }
    }

    func refreshWatching() async {
        guard let data = try? await send("GET", "/watch", [:]),
              let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        watching = Self.watching(in: answer)
    }

    private static func watching(in answer: [String: Any]) -> Watching? {
        guard let now = answer["now"] as? [String: Any], let id = now["id"] as? String else { return nil }
        return Watching(id: id, name: now["name"] as? String ?? "", at: (now["at"] as? NSNumber)?.doubleValue ?? 0,
                        length: (now["length"] as? NSNumber)?.doubleValue ?? 0, playing: now["playing"] as? Bool ?? false)
    }

    func watch(_ video: CarVideo) async {
        await askAboutVideos {
            _ = try await self.send("POST", "/watch", ["id": video.id], timeout: 60)
            self.message = "“\(video.name)” is opening on the car."
            // The car's screen begins it within a second.
            try? await Task.sleep(for: .seconds(2))
            await self.refreshWatching()
        }
    }

    enum VideoButton: String { case toggle, stop, back, ahead }

    func press(_ button: VideoButton) async {
        await askAboutVideos {
            _ = try await self.send("POST", "/watch", ["do": button.rawValue])
            try? await Task.sleep(for: .milliseconds(400))
            await self.refreshWatching()
        }
    }

    func delete(_ video: CarVideo) async {
        await askAboutVideos {
            _ = try await self.send("DELETE", "/movies", ["id": video.id], timeout: 60)
            self.videos?.removeAll { $0.id == video.id }
        }
    }

    private func askAboutVideos(_ action: () async throws -> Void) async {
        do {
            try await action()
        } catch let r as Refused {
            if r.status == 401 { return unpaired() }
            // An older Bluetooth+ and a stick that was taken out both answer 404.
            message = r.status == 404 ? (videos == nil ? "Update Bluetooth+ on the car to watch videos." : "That video isn't on the car anymore.")
                : "The car refused that."
        } catch {
            lost(error)
        }
    }

    @discardableResult
    func open(_ link: String) async -> Bool {
        var text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil else {
            message = "That isn't a web link."
            return false
        }
        do {
            _ = try await send("POST", "/open", ["url": url.absoluteString])
            message = "Opened on the car."
            return true
        } catch let r as Refused {
            if r.status == 401 {
                unpaired()
            } else {
                message = r.status == 501 ? "The car has no browser." : r.status == 404 ? "Update Bluetooth+ on the car first." : "The car refused this link."
            }
        } catch {
            lost(error)
        }
        return false
    }

    // MARK: Navigation

    struct Place: Identifiable, Equatable {
        let id = UUID()
        var name: String
        var detail = ""
        /// An address, "latitude,longitude" or a link from a map app.
        var to: String
    }

    enum Destination: String { case home, work }

    /// The link in shared text such as "Cafe https://maps.app.goo.gl/…".
    static func link(in text: String) -> URL? {
        guard text.contains("://"), let finder = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let url = finder.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.url
        return ["http", "https"].contains(url?.scheme?.lowercased() ?? "") ? url : nil
    }

    func places(for text: String) async -> [Place] {
        let r = MKLocalSearch.Request()
        r.naturalLanguageQuery = text
        if let here = phoneLocation.latest?.coordinate {
            r.region = MKCoordinateRegion(center: here, latitudinalMeters: 50_000, longitudinalMeters: 50_000)
        }
        guard let found = try? await MKLocalSearch(request: r).start() else { return [] }
        return found.mapItems.prefix(5).map { item in
            let c = item.placemark.coordinate
            return Place(name: item.name ?? text, detail: item.placemark.title ?? "",
                         to: String(format: "%.6f,%.6f", locale: Locale(identifier: "en_US_POSIX"), c.latitude, c.longitude))
        }
    }

    /// The place behind a map link. The car reads links from Google Maps itself, but not those from Apple Maps.
    func place(from link: URL) async -> Place {
        let unread = Place(name: "", to: link.absoluteString)
        guard let host = link.host?.lowercased(), ["maps.apple.com", "maps.apple"].contains(host) else { return unread }
        if let place = Self.applePlace(link) { return place }
        // A short link leads to the long one.
        guard let (_, response) = try? await session.data(for: URLRequest(url: link, timeoutInterval: 8)),
              let long = response.url else { return unread }
        return Self.applePlace(long) ?? unread
    }

    private static func applePlace(_ link: URL) -> Place? {
        let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ key: String) -> String? {
            let v = items.first { $0.name == key }?.value?
                .replacingOccurrences(of: "+", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return v?.isEmpty == false ? v : nil
        }
        guard let to = value("daddr") ?? value("destination") ?? value("coordinate") ?? value("ll") ?? value("address") ?? value("q")
        else { return nil }
        return Place(name: value("name") ?? value("q") ?? "", to: to)
    }

    /// Sends a link from the share menu: a place goes to the car's map, anything else to its browser.
    func deliver(_ link: URL) async -> (sent: Bool, message: String) {
        message = nil
        guard await connect() else {
            return (false, message ?? (isPaired ? "The car didn't answer. Check that it's on this iPhone's hotspot." : "Connect to the car in Menu › Car first."))
        }
        let sent = SharedInbox.isMapLink(link) ? await navigate(to: await place(from: link)) : await open(link.absoluteString)
        return (sent, message ?? (sent ? "Sent to the car." : "The car didn't take this link."))
    }

    /// Starts the way there on the car, or saves the place as home or work.
    @discardableResult
    func navigate(to place: Place, saveAs: Destination? = nil) async -> Bool {
        var query = ["to": place.to, "name": place.name]
        query["as"] = saveAs?.rawValue
        do {
            let data = try await send("POST", "/navigate", query)
            message = saveAs == nil ? began(data) : "Saved as \(saveAs == .home ? "home" : "work") on the car."
            return true
        } catch let r as Refused {
            switch r.status {
            case 401: unpaired()
            case 404, 411: message = "Update Bluetooth+ on the car first."
            case 501: message = "The car has no map app."
            default: message = "The car refused this place."
            }
        } catch {
            lost(error)
        }
        return false
    }

    /// The car either started its map app, or asks this iPhone to find the way.
    private func began(_ answer: Data) -> String {
        guard let a = try? JSONSerialization.jsonObject(with: answer) as? [String: Any], let to = a["route"] as? String
        else { return "Sent to the car's map." }
        return CarRoute.shared.start(to: to, name: a["name"] as? String ?? "")
            ? "The next turn will show on the car." : "Open Grim to start the directions."
    }

    typealias Answer = (done: Bool, message: String)

    private static let away = "The car didn't answer. Check that it's on this iPhone's hotspot."

    /// For Siri: the way to the place that is saved on the car.
    func go(to saved: Destination) async -> Answer {
        guard isPaired else { return (false, "Connect to the car in Grim's Car screen first.") }
        guard await connect() else { return (false, Self.away) }
        do {
            return (true, began(try await send("POST", "/navigate", ["saved": saved.rawValue])))
        } catch let r as Refused {
            switch r.status {
            case 401: unpaired(); return (false, "Connect to the car in Grim's Car screen first.")
            case 409: return (false, "Save \(saved == .home ? "Home" : "Work") on the car's Map page first.")
            case 501: return (false, "The car has no map app.")
            default: return (false, "Update Bluetooth+ on the car first.")
            }
        } catch {
            return (false, Self.away)
        }
    }

    func play(list: String) async -> Answer {
        guard isPaired else { return (false, "Connect to the car in Grim's Car screen first.") }
        guard await connect() else { return (false, Self.away) }
        do {
            _ = try await send("POST", "/play", ["list": list])
            return (true, "Playing \(list).")
        } catch let r as Refused {
            if r.status == 401 { unpaired() }
            return (false, r.status == 409 ? "The car doesn't have that list. Is the USB stick in?"
                : r.status == 401 ? "Connect to the car in Grim's Car screen first." : "Update Bluetooth+ on the car first.")
        } catch {
            return (false, Self.away)
        }
    }

    // MARK: Directions from this iPhone

    enum TurnAnswer { case shown, stopped, outdated, unanswered }

    /// Shows the next turn on the car.
    func show(turn: [String: String]) async -> TurnAnswer {
        do {
            let data = try await send("POST", "/turn", turn, timeout: 5)
            let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            return answer?["stop"] as? Bool == true ? .stopped : .shown
        } catch let r as Refused {
            if r.status == 401 { unpaired() }
            return r.status == 404 || r.status == 411 ? .outdated : r.status == 401 ? .stopped : .unanswered
        } catch {
            return .unanswered
        }
    }

    var here: CLLocation? { phoneLocation.latest }
    var locationDenied: Bool { phoneLocation.isDenied }
    /// iOS doesn't let an app start using the location while it's in the background.
    var canLocate: Bool { phoneLocation.isRunning || UIApplication.shared.applicationState != .background }

    func locate(_ on: Bool) {
        if on { phoneLocation.start(.route) } else { phoneLocation.stop(.route) }
    }

    // MARK: Welcome screen

    func shareCalendar(_ on: Bool) {
        guard on else {
            sharesCalendar = false
            Task { await sendToday() }     // takes them off the car
            return
        }
        CalendarImportManager.requestAccess { granted in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.sharesCalendar = granted
                if granted {
                    await self.sendToday()
                } else {
                    self.message = "Allow Full Access for Grim in Settings › Privacy & Security › Calendars."
                }
            }
        }
    }

    private var voiceTask: Task<Void, Never>?

    /// The car keeps this for its next start, because it greets before this iPhone is connected.
    private func sendToday() async {
        lastToday = Date()
        var today: [String: Any] = [:]
        let car = parked.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        if let sky = await LibraryWeather.shared.forCar(phone: phoneLocation.latest?.coordinate, car: car) {
            today = ["temp": sky.temperature, "sky": sky.label, "icon": sky.icon]
        }
        let events = sharesCalendar ? CalendarImportManager.nextForCar() : []
        today["events"] = events
        // An older Bluetooth+ can't speak and refuses this.
        let wishes = (try? await send("GET", "/voice", [:])).flatMap { try? JSONDecoder().decode(CarVoice.Wishes.self, from: $0) }
        var parts: [CarVoice.Part] = []
        if let wishes, wishes.on {
            parts = CarVoice.greetings(wishes)
            let next = events.first.flatMap { event -> CarVoice.Appointment? in
                guard let title = event["t"] as? String, let at = event["at"] as? Int64 else { return nil }
                let start = Date(timeIntervalSince1970: Double(at) / 1000)
                return start.timeIntervalSinceNow < 12 * 3600 ? CarVoice.Appointment(title: title, start: start) : nil
            }
            if let news = CarVoice.news(wishes, temperature: today["temp"] as? String, sky: today["sky"] as? String, next: next) {
                parts.append(news)
                today["say"] = news.version     // the car waits for the sound with this version
                if let next { today["until"] = Int64(next.start.timeIntervalSince1970 * 1000) }
            }
        }
        guard let body = try? JSONSerialization.data(withJSONObject: today) else { return }
        do {
            _ = try await send("PUT", "/today", [:], body: body)
        } catch {
            // An older Bluetooth+ has no welcome screen, and a lost link shows with the next request.
        }
        // In its own task, because making a voice takes a while and the car's buttons must not wait for it.
        if let wishes, voiceTask == nil {
            voiceTask = Task {
                await sendVoice(parts, wishes)
                voiceTask = nil
            }
        }
    }

    /// Makes and sends only the parts of the spoken welcome that changed, the news first.
    private func sendVoice(_ parts: [CarVoice.Part], _ wishes: CarVoice.Wishes) async {
        for part in parts.reversed() where wishes.have[part.key] != part.version {
            guard let sound = await CarVoice.sound(part) else { continue }
            do {
                _ = try await send("PUT", "/voice", ["part": part.key, "v": part.version], body: sound)
            } catch {
                return      // the next round tries again
            }
        }
    }

    // MARK: Pictures of contacts

    func shareFaces(_ on: Bool) {
        guard on else {
            sharesFaces = false
            facesNote = nil
            sendFaces()     // takes them off the car
            return
        }
        Task {
            sharesFaces = await CarFaces.requestAccess()
            if sharesFaces {
                sendFaces()
            } else {
                message = "Allow Contacts for Grim in Settings › Privacy & Security › Contacts."
            }
        }
    }

    /// Sends only what is new, and takes away what is gone from this iPhone.
    private func sendFaces() {
        let before = facesTask
        before?.cancel()
        guard isPaired, sharesFaces || facesOnCar else { return }
        lastFaces = Date()
        facesTask = Task {
            // A picture still on its way must not arrive after the car was told to forget them all.
            await before?.value
            do {
                guard sharesFaces, CarFaces.isAllowed else {
                    _ = try await send("DELETE", "/faces", [:])
                    facesOnCar = false
                    facesNote = nil
                    return
                }
                let answer = try await send("GET", "/faces", [:])
                let onCar = try JSONSerialization.jsonObject(with: answer) as? [String: String] ?? [:]
                let faces = try await CarFaces.all()
                let wanted = Set(faces.map(\.id))
                for id in onCar.keys where !wanted.contains(id) {
                    try Task.checkCancellation()
                    _ = try await send("DELETE", "/faces", ["id": id])
                }
                let new = faces.filter { onCar[$0.id] != $0.version }
                var unread = 0
                for (i, face) in new.enumerated() {
                    try Task.checkCancellation()
                    facesNote = "Sending picture \(i + 1) of \(new.count)…"
                    guard let body = await CarFaces.body(face) else {
                        unread += 1
                        continue
                    }
                    try Task.checkCancellation()
                    facesOnCar = true
                    _ = try await send("PUT", "/faces", [:], body: body)
                }
                let count = faces.count - unread
                facesNote = count == 0 ? "None of your contacts has a picture."
                    : "\(count) picture\(count == 1 ? " is" : "s are") on the car."
            } catch let r as Refused where r.status == 401 {
                facesNote = nil
                unpaired()
            } catch is Refused {
                facesNote = "Update Bluetooth+ on the car first."
            } catch {
                // Goes on from here the next time the car answers. A newer task has taken over after a cancel.
                guard !Task.isCancelled else { return }
                lastFaces = .distantPast
                facesNote = sharesFaces ? "Goes on when the car is connected." : "They leave the car when it's connected."
            }
        }
    }

    // MARK: Parking spot, copied text and wallpaper

    func forgetParked() { parked = nil }

    func sendText(_ text: String) async {
        await tell("Copied to the car. Hold a text field there to paste.") {
            _ = try await self.send("PUT", "/clip", [:], body: Data(text.utf8))
        }
    }

    func fetchText() async {
        await tell(nil) {
            let data = try await self.send("GET", "/clip", [:])
            let text = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["text"] as? String ?? ""
            if !text.isEmpty { UIPasteboard.general.string = text }
            self.message = text.isEmpty ? "Nothing is copied on the car." : "Copied from the car: “\(text.prefix(60))”"
        }
    }

    func sendWallpaper(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self), let picture = await Self.wallpaper(data) else {
            message = "That picture couldn't be read."
            return
        }
        await tell("The wallpaper is on the car.") {
            _ = try await self.send("PUT", "/wallpaper", [:], body: picture)
        }
    }

    func removeWallpaper() async {
        await tell("The wallpaper is gone from the car.") {
            _ = try await self.send("POST", "/wallpaper", ["off": "1"])
        }
    }

    /// Does something on the car and says how it went.
    private func tell(_ done: String?, _ action: () async throws -> Void) async {
        do {
            try await action()
            if let done { message = done }
        } catch let r as Refused {
            if r.status == 401 {
                unpaired()
            } else {
                message = r.status == 413 ? "That's too big for the car." : "Update Bluetooth+ on the car first."
            }
        } catch {
            lost(error)
        }
    }

    /// Cut to the car's screen, so the unit has little to do.
    private nonisolated static func wallpaper(_ data: Data) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
            let size = CGSize(width: 1024, height: 600)
            let scale = max(size.width / image.size.width, size.height / image.size.height)
            let drawn = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { _ in
                image.draw(in: CGRect(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2,
                                      width: drawn.width, height: drawn.height))
            }
        }.value
    }

    private func shareLocation() {
        stopLocation()
        guard sharesLocation, isPaired else { return }
        phoneLocation.start(.gps)
        locationTask = Task { [weak self] in
            await self?.sendLocations()
            // Stopped by a change of the switch: the new task owns the location now.
            guard !Task.isCancelled else { return }
            self?.phoneLocation.stop(.gps)
            self?.locationTask = nil
        }
    }

    private func stopLocation() {
        locationTask?.cancel()
        locationTask = nil
        phoneLocation.stop(.gps)
        locationNote = nil
    }

    /// Sends each new location, and repeats the last one while the car stands still.
    private func sendLocations() async {
        var lastSent = Date.distantPast, lastAnswer = Date(), sentTime: Date?
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            if phoneLocation.isDenied {
                locationNote = "Allow Location for Grim in Settings › Privacy & Security › Location Services."
                continue
            }
            // An old location would put the car in the wrong place.
            guard let l = phoneLocation.latest, l.horizontalAccuracy >= 0, l.timestamp.timeIntervalSinceNow > -30 else { continue }
            guard l.timestamp != sentTime || lastSent.timeIntervalSinceNow < -5 else { continue }
            func n(_ v: Double) -> String { String(format: "%.7f", locale: Locale(identifier: "en_US_POSIX"), v) }
            var query = ["lat": n(l.coordinate.latitude), "lon": n(l.coordinate.longitude), "acc": n(l.horizontalAccuracy), "alt": n(l.altitude)]
            if l.speed >= 0 { query["speed"] = n(l.speed) }
            if l.course >= 0 { query["course"] = n(l.course) }
            do {
                _ = try await send("POST", "/location", query, timeout: 5)
                if Task.isCancelled { return }
                lastSent = Date()
                lastAnswer = lastSent
                sentTime = l.timestamp
                locationNote = "The car uses this iPhone's location."
            } catch let r as Refused {
                if r.status == 401 { return unpaired() }
                guard r.status == 409 else {
                    locationNote = "Update Bluetooth+ on the car first."
                    return
                }
                lastAnswer = Date()
                locationNote = "On the car, open Developer options, tap “Select mock location app” and pick Bluetooth+."
                try? await Task.sleep(for: .seconds(5))
            } catch {
                if Task.isCancelled { return }
                locationNote = "The car isn't answering."
                // Out of the car, the GPS must not drain the battery. It starts again when Grim opens.
                if lastAnswer.timeIntervalSinceNow < -180 { return }
                try? await Task.sleep(for: .seconds(4))
                if await reachable(), !Task.isCancelled { follow() }
            }
        }
    }

    private func upload(_ file: URL, to path: String, name: String, number: Int, extra: [String: String] = [:]) async throws {
        guard let r = request("PUT", path, ["name": name].merging(extra) { $1 }, timeout: 60) else { throw URLError(.badURL) }
        let progress = UploadProgress { [weak self] f in
            Task { @MainActor in
                guard let self, self.sending?.number == number else { return }
                self.sending?.fraction = f
            }
        }
        let (_, response) = try await session.upload(for: r, fromFile: file, delegate: progress)
        try Self.check(response)
    }

    // MARK: Requests

    func unpaired() {
        stopLocation()
        token = nil
        sentCovers = []
        sentLyrics = []
        onCar = [:]
        status = .needsCode
        message = "The car doesn't know this iPhone anymore. Enter the code again."
    }

    func lost(_ error: Error) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        status = .notFound
        message = "The connection to the car was lost."
    }

    private func request(_ method: String, _ path: String, _ query: [String: String] = [:],
                         host other: String? = nil, timeout: TimeInterval = 20) -> URLRequest? {
        guard let h = other ?? host else { return nil }
        // Only plain ASCII stays as it is: "+" and "&" are part of many song titles.
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let q = query.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")" }.joined(separator: "&")
        guard let url = URL(string: "http://\(h):\(Self.port)\(path)" + (q.isEmpty ? "" : "?" + q)) else { return nil }
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = method
        // The token goes to the paired car only, never to addresses that are still being tried.
        if other == nil, let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return r
    }

    func send(_ method: String, _ path: String, _ query: [String: String],
                      body: Data? = nil, timeout: TimeInterval = 20) async throws -> Data {
        guard let r = request(method, path, query, timeout: timeout) else { throw URLError(.badURL) }
        let (data, response) = body == nil ? try await session.data(for: r) : try await session.upload(for: r, from: body!)
        try Self.check(response)
        return data
    }

    /// The car's log as a file that is named after the unit and its version.
    func fetchLog() async throws -> URL {
        guard let r = request("GET", "/log", [:], timeout: 60) else { throw URLError(.badURL) }
        let (data, response) = try await session.data(for: r)
        try Self.check(response)
        let about = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        let given = about.components(separatedBy: "\"").dropFirst().first ?? ""
        let isSafe = given.range(of: "^[A-Za-z0-9._-]{1,120}\\.txt$", options: .regularExpression) != nil
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(isSafe ? given : "bluetooth-plus-log.txt")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let phone = "\n==== Sent with Grim \(version) on \(UIDevice.current.model), iOS \(UIDevice.current.systemVersion)\n"
        try (data + Data(phone.utf8)).write(to: file, options: .atomic)
        return file
    }

    private static func check(_ response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 { throw Refused(status: status) }
    }
}

/// The location while the car uses it. It goes on in the background, where iOS shows its blue sign for that.
@MainActor
private final class PhoneLocation: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private(set) var latest: CLLocation?
    /// The map app on the car and the directions can both need it.
    enum User { case gps, route }
    private var users: Set<User> = []
    var isRunning: Bool { !users.isEmpty }
    var isDenied: Bool { [.denied, .restricted].contains(manager.authorizationStatus) }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
    }

    func start(_ user: User) {
        users.insert(user)
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
    }

    func stop(_ user: User) {
        users.remove(user)
        guard users.isEmpty else { return }
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        latest = nil
    }

    // The manager was made on the main thread, so it also calls there.
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        // Set only while the location is in use, so this is the answer to the question from start().
        if manager.allowsBackgroundLocationUpdates { manager.startUpdatingLocation() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { latest = locations.last }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

/// A video from the photo library, copied to where it can be converted.
private struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent(received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}

private final class UploadProgress: NSObject, URLSessionTaskDelegate {
    private let changed: @Sendable (Double) -> Void
    init(_ changed: @escaping @Sendable (Double) -> Void) { self.changed = changed }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        changed(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
    }
}

// MARK: - Screen

struct CarLinkView: View {
    var bottomInset: CGFloat = 0

    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @ObservedObject private var playlists = CarPlaylistStore.shared
    @ObservedObject private var link = CarLink.shared
    @ObservedObject private var route = CarRoute.shared
    @ObservedObject private var library = MusicLibrary.shared

    @State private var code = ""
    @State private var address = ""
    @State private var selected: Set<URL> = []
    @State private var webLink = ""
    @State private var destination = ""
    @State private var places: [CarLink.Place] = []
    @State private var findingPlaces = false
    @State private var video: PhotosPickerItem?
    @State private var picture: PhotosPickerItem?
    @State private var confirmForget = false
    @FocusState private var focused: Bool

    private var accent: Color { accentManager.current.accent }

    private var songs: [MusicTrack] {
        library.tracks.filter { $0.url.isFileURL && CarLink.playable.contains($0.url.pathExtension.lowercased()) }
    }

    private var playlistsPage: some View {
        let waiting = playlists.edits.count
        let about: String
        if waiting > 0 {
            about = waiting == 1 ? "1 change waits for the car" : "\(waiting) changes wait for the car"
        } else if link.status == .connected {
            about = "Make and edit the lists on the car's USB"
        } else {
            about = "Edit them now, and the car gets them next time"
        }
        return page("music.note.list", "Playlists", about) { CarPlaylistsView(bottomInset: bottomInset) }
    }

    private func page<Page: View>(_ sign: String, _ title: String, _ about: String, @ViewBuilder _ open: @escaping () -> Page) -> some View {
        NavigationLink { open() } label: {
            HStack(spacing: 12) {
                Image(systemName: sign).font(.title2).foregroundStyle(accent).frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundStyle(tokens.colors.textPrimary)
                    Text(about).font(.footnote).foregroundStyle(tokens.colors.textSecondary)
                }
                Spacer()
                Image(systemName: "chevron.forward").foregroundStyle(tokens.colors.textSecondary).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .menuCardStyle()
        }
        .buttonStyle(PressableRowStyle())
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                connection
                if let message = link.message {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(tokens.colors.textSecondary)
                        .padding(.horizontal, 4)
                }
                // Stays while the car is out of reach, because it finds the car again by itself.
                if link.isPaired {
                    page("playpause.circle", "Remote Control", "Play, skip and choose songs on the car (experimental)") { CarRemoteView(bottomInset: bottomInset) }
                }
                if let parked = link.parked { parkedCard(parked) }
                if link.isPaired { CarLogCard() }
                if link.status == .connected {
                    covers
                    navigation
                    CarStartSoundCard()
                    CarVideosCard()
                    page("externaldrive", "USB Files", "Open folders, send, copy, rename and delete") { CarFilesView(bottomInset: bottomInset) }
                    page("wand.and.stars", "Fix My Songs", "Find missing names, covers and lyrics") { CarSongsView(bottomInset: bottomInset) }
                    playlistsPage
                    extras
                    songSection
                } else {
                    if playlists.copy != nil { playlistsPage }
                    steps
                }
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: bottomInset) }
        .menuScreenBackground(image: nil)
        .navigationTitle("Car")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if link.isPaired {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Forget") { confirmForget = true }
                }
            }
        }
        .confirmationDialog("Forget this car?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget Car", role: .destructive) { link.forget() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Songs already on the car stay there. To connect again, you need a new code.")
        }
        .task {
            link.search()
            await library.reload()
        }
    }

    // MARK: Connection

    private var connection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: link.status == .connected ? "car.fill" : "car")
                    .font(.title2)
                    .foregroundStyle(accent)
                    .frame(width: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle).font(.headline).foregroundStyle(tokens.colors.textPrimary)
                    if let host = link.host, link.status == .connected || link.status == .needsCode {
                        Text("Bluetooth+ at \(host)").font(.footnote).foregroundStyle(tokens.colors.textSecondary)
                    }
                }
                Spacer()
                if link.status == .searching {
                    ProgressView()
                } else if link.status == .notFound || link.status == .idle {
                    Button("Search") { link.search() }.buttonStyle(.bordered).tint(accent)
                }
            }
            if link.status == .needsCode {
                entry("Code from the car", text: $code, button: "Pair", keyboard: .numberPad) {
                    await link.pair(code: code)
                    code = ""
                }
            } else if link.status == .notFound {
                entry("Address, such as 172.20.10.3", text: $address, button: "Connect", keyboard: .decimalPad) {
                    // Some regions have a comma on this keyboard.
                    link.use(address: address.replacingOccurrences(of: ",", with: "."))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .menuCardStyle()
    }

    private var statusTitle: String {
        switch link.status {
        case .idle: return "Not connected"
        case .searching: return "Looking for the car…"
        case .notFound: return "Car not found"
        case .needsCode: return "Car found"
        case .connected: return "Connected"
        }
    }

    private func entry(_ prompt: String, text: Binding<String>, button: String, keyboard: UIKeyboardType,
                       action: @escaping () async -> Void) -> some View {
        HStack(spacing: 10) {
            TextField(prompt, text: text)
                .keyboardType(keyboard)
                .focused($focused)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(tokens.colors.groupBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Button(button) {
                focused = false
                Task { await action() }
            }
            .buttonStyle(.borderedProminent)
            .tint(accent)
            .disabled(text.wrappedValue.isEmpty)
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How to connect").menuSectionHeaderStyle()
            VStack(alignment: .leading, spacing: 12) {
                step(1, "Turn on Personal Hotspot on this iPhone, and Maximize Compatibility.")
                step(2, "Connect the car's unit to the hotspot in its Wi-Fi settings.")
                step(3, "In Bluetooth+ on the unit, open Setup and turn on “Grim on your iPhone”.")
                step(4, "Enter the code from that page here. You do this once.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .menuCardStyle()
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(.subheadline.bold().monospacedDigit()).foregroundStyle(accent)
            Text(text).font(.subheadline).foregroundStyle(tokens.colors.textPrimary)
        }
    }

    // MARK: Parking spot

    private func parkedCard(_ parked: CarLink.Parked) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "parkingsign.circle.fill").font(.title2).foregroundStyle(accent).frame(width: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Where I parked").font(.headline).foregroundStyle(tokens.colors.textPrimary)
                Text("The car was last seen \(parked.date, format: .relative(presentation: .named)).")
                    .font(.footnote).foregroundStyle(tokens.colors.textSecondary)
            }
            Spacer()
            Link("Walk There", destination: parked.walk).buttonStyle(.bordered).tint(accent)
        }
        .menuCardStyle()
        .contextMenu { Button("Forget This Place", systemImage: "trash", role: .destructive) { link.forgetParked() } }
    }

    // MARK: Covers

    private var covers: some View {
        VStack(alignment: .leading, spacing: 14) {
            followsMusic
            Divider()
            Toggle(isOn: Binding(get: { link.followsAppleMusic }, set: { link.followAppleMusic($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Music too").font(.headline).foregroundStyle(tokens.colors.textPrimary)
                    Text("Sends the cover of the song in the Music app and lets you move it from the car. iOS pauses Grim in the background, so turn on the location for the car's map to keep this going.")
                        .font(.footnote)
                        .foregroundStyle(tokens.colors.textSecondary)
                }
            }
            .tint(accent)
            .disabled(!link.followsMusic)
            Divider()
            Toggle(isOn: Binding(get: { link.sharesCalendar }, set: { link.shareCalendar($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show my appointments on the car").font(.headline).foregroundStyle(tokens.colors.textPrimary)
                    Text("The welcome screen shows the next one. Up to five from the next three days are kept on the car, where others can see them.")
                        .font(.footnote)
                        .foregroundStyle(tokens.colors.textSecondary)
                }
            }
            .tint(accent)
            Divider()
            Toggle(isOn: Binding(get: { link.sharesFaces }, set: { link.shareFaces($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show who is calling").font(.headline).foregroundStyle(tokens.colors.textPrimary)
                    Text(link.facesNote ?? "Your contacts' pictures fill the car's screen when they call. The pictures and their numbers are kept on the car.")
                        .font(.footnote)
                        .foregroundStyle(tokens.colors.textSecondary)
                }
            }
            .tint(accent)
        }
        .menuCardStyle()
    }

    private var followsMusic: some View {
        Toggle(isOn: $link.followsMusic) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Show my music on the car").font(.headline).foregroundStyle(tokens.colors.textPrimary)
                Text("Sends the cover and lyrics of the song that plays in Grim, and lets you pick songs and move them from the car. Also sends the battery and the weather.")
                    .font(.footnote)
                    .foregroundStyle(tokens.colors.textSecondary)
            }
        }
        .tint(accent)
    }

    // MARK: Navigation

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let name = route.name {
                HStack(spacing: 12) {
                    Text("To \(name)").font(.headline).foregroundStyle(tokens.colors.textPrimary).lineLimit(1)
                    Spacer()
                    Button("Stop", role: .destructive) { route.stop() }.buttonStyle(.bordered)
                }
            }
            if let note = route.note {
                Text(note).font(.footnote).foregroundStyle(tokens.colors.textSecondary)
            }
            entry("Address, place or map link", text: $destination, button: "Find", keyboard: .default) { await find() }
                .disabled(findingPlaces)
            if findingPlaces { ProgressView().frame(maxWidth: .infinity) }
            ForEach(places) { place in
                HStack(spacing: 8) {
                    Button {
                        Task { await go(place) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(place.name).foregroundStyle(tokens.colors.textPrimary).lineLimit(1)
                            if !place.detail.isEmpty {
                                Text(place.detail).font(.footnote).foregroundStyle(tokens.colors.textSecondary).lineLimit(2)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(PressableRowStyle())
                    Menu {
                        Button("Save as Home on the Car", systemImage: "house") { save(place, .home) }
                        Button("Save as Work on the Car", systemImage: "briefcase") { save(place, .work) }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
                    }
                    .tint(accent)
                    .accessibilityLabel("Save \(place.name)")
                }
            }
            Divider()
            Toggle(isOn: $link.sharesLocation) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Be the car's GPS").font(.headline).foregroundStyle(tokens.colors.textPrimary)
                    Text(link.locationNote ?? "The car's map app uses this iPhone's location, also while Grim is in the background. Uses more battery.")
                        .font(.footnote)
                        .foregroundStyle(tokens.colors.textSecondary)
                }
            }
            .tint(accent)
        }
        .menuCardStyle()
    }

    private func find() async {
        let text = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let url = CarLink.link(in: text) {
            await go(await link.place(from: url))
            return
        }
        findingPlaces = true
        let found = await link.places(for: text)
        findingPlaces = false
        // The car's own map may still know what Apple's search doesn't.
        places = found.isEmpty ? [CarLink.Place(name: text, detail: "Search for this on the car", to: text)] : found
    }

    private func go(_ place: CarLink.Place) async {
        await link.navigate(to: place)
        places = []
        destination = ""
    }

    private func save(_ place: CarLink.Place, _ kind: CarLink.Destination) {
        Task { await link.navigate(to: place, saveAs: kind) }
    }

    // MARK: Link and video

    private var extras: some View {
        VStack(alignment: .leading, spacing: 14) {
            entry("Web link to open on the car", text: $webLink, button: "Open", keyboard: .URL) {
                await link.open(webLink)
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            Divider()
            HStack(spacing: 12) {
                PasteButton(payloadType: String.self) { texts in
                    guard let text = texts.first else { return }
                    Task { @MainActor in await link.sendText(text) }
                }
                .tint(accent)
                Text("to the car").font(.subheadline).foregroundStyle(tokens.colors.textSecondary)
                Spacer()
                Button("Copy from Car") { Task { await link.fetchText() } }.buttonStyle(.bordered).tint(accent)
            }
            Divider()
            HStack(spacing: 12) {
                PhotosPicker(selection: $picture, matching: .images) {
                    Label("Send a Wallpaper", systemImage: "photo").frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.bordered)
                Button("Remove") { Task { await link.removeWallpaper() } }.buttonStyle(.bordered)
            }
            .tint(accent)
            PhotosPicker(selection: $video, matching: .videos) {
                Label("Send a Video for the Idle Screen", systemImage: "film")
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.bordered)
            .tint(accent)
            .disabled(link.sending != nil)
        }
        .menuCardStyle()
        .onChange(of: video) { _, item in
            guard let item else { return }
            link.sendVideo(.photos(item), toWatch: false)
            video = nil
        }
        .onChange(of: picture) { _, item in
            guard let item else { return }
            Task { await link.sendWallpaper(item) }
            picture = nil
        }
    }

    // MARK: Songs

    @ViewBuilder
    private var songSection: some View {
        let all = songs
        let new = all.filter { !link.isOnCar($0) }
        let chosen = all.filter { selected.contains($0.url) }

        VStack(alignment: .leading, spacing: 10) {
            Text("Songs").menuSectionHeaderStyle()
            VStack(alignment: .leading, spacing: 12) {
                if let s = link.sending {
                    ProgressView(value: s.fraction) {
                        Text("Sending \(s.number) of \(s.count)").font(.subheadline.bold().monospacedDigit())
                    } currentValueLabel: {
                        Text(s.title).lineLimit(1)
                    }
                    .tint(accent)
                    Text("Keep Grim open until this is done.")
                        .font(.footnote)
                        .foregroundStyle(tokens.colors.textSecondary)
                    Button("Stop") { link.stopSending() }.buttonStyle(.bordered)
                } else if all.isEmpty {
                    Text(library.isLoading ? "Reading your songs…" : "No songs in Grim's files.")
                        .font(.subheadline)
                        .foregroundStyle(tokens.colors.textSecondary)
                } else {
                    Text("\(new.count) of \(all.count) songs aren't on the car yet.")
                        .font(.subheadline)
                        .foregroundStyle(tokens.colors.textSecondary)
                    Button {
                        link.sendSongs(chosen.isEmpty ? new : chosen)
                        selected = []
                    } label: {
                        Text(chosen.isEmpty ? "Send All New Songs" : "Send \(chosen.count) Selected")
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .disabled(chosen.isEmpty && new.isEmpty)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .menuCardStyle()
        }

        ForEach(all) { track in
            songRow(track, onCar: link.isOnCar(track))
        }
    }

    private func songRow(_ track: MusicTrack, onCar: Bool) -> some View {
        let picked = selected.contains(track.url)
        return Button {
            if picked { selected.remove(track.url) } else { selected.insert(track.url) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(picked ? accent : tokens.colors.textSecondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).foregroundStyle(tokens.colors.textPrimary).lineLimit(1)
                    Text(track.subtitle).font(.footnote).foregroundStyle(tokens.colors.textSecondary).lineLimit(1)
                }
                Spacer()
                if onCar {
                    Image(systemName: "car.fill")
                        .foregroundStyle(tokens.colors.textSecondary)
                        .accessibilityLabel("On the car")
                }
            }
            .frame(minHeight: 44)
        }
        .buttonStyle(PressableRowStyle())
        .disabled(link.sending != nil)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

/// The videos on the car's USB stick: send one, play it there and steer it.
private struct CarVideosCard: View {
    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @ObservedObject private var link = CarLink.shared

    @State private var picked: PhotosPickerItem?
    @State private var choosingFile = false
    @State private var leaving: CarLink.CarVideo?
    @State private var showsAll = false

    private var accent: Color { accentManager.current.accent }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Videos on the car's USB").menuSectionHeaderStyle()
            VStack(alignment: .leading, spacing: 14) {
                if let now = link.watching {
                    player(now)
                    Divider()
                }
                Text("Send a video and it plays on the car once, with sound. The car hides the picture while you drive.")
                    .font(.footnote)
                    .foregroundStyle(tokens.colors.textSecondary)
                HStack(spacing: 12) {
                    PhotosPicker(selection: $picked, matching: .videos) {
                        Label("Photos", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity, minHeight: 32)
                    }
                    Button { choosingFile = true } label: {
                        Label("Files", systemImage: "folder").frame(maxWidth: .infinity, minHeight: 32)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .disabled(link.sending != nil)
                if let s = link.sending {
                    ProgressView(value: s.fraction) { Text(s.title).font(.subheadline).lineLimit(1) }.tint(accent)
                    HStack {
                        Text("Keep Grim open until this is done.").font(.footnote).foregroundStyle(tokens.colors.textSecondary)
                        Spacer()
                        Button("Stop") { link.stopSending() }.buttonStyle(.bordered)
                    }
                }
                list
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .menuCardStyle()
        }
        .task { await link.refreshVideos() }
        .task(id: link.watching != nil) {
            // Follows the place in the video, and notices when it ends.
            while !Task.isCancelled, link.watching != nil {
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { await link.refreshWatching() }
            }
        }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            link.sendVideo(.photos(item), toWatch: true)
            picked = nil
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.movie]) { result in
            if case .success(let url) = result { link.sendVideo(.file(url), toWatch: true) }
        }
        .confirmationDialog("Delete this video from the car?", isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }),
                            titleVisibility: .visible, presenting: leaving) { video in
            Button("Delete", role: .destructive) { Task { await link.delete(video) } }
            Button("Cancel", role: .cancel) {}
        } message: { video in
            Text(video.name)
        }
    }

    @ViewBuilder
    private var list: some View {
        if let videos = link.videos {
            HStack {
                Text(videos.isEmpty ? "No videos on the car yet." : "\(videos.count) on the car")
                Spacer()
                if link.freeOnCar > 0 { Text("\(link.freeOnCar.formatted(.byteCount(style: .file))) free") }
                Button { Task { await link.refreshVideos() } } label: { Image(systemName: "arrow.clockwise").frame(minWidth: 44, minHeight: 44) }
                    .accessibilityLabel("Read the car's USB again")
            }
            .font(.subheadline)
            .foregroundStyle(tokens.colors.textSecondary)
            ForEach(showsAll ? videos : Array(videos.prefix(6))) { row($0) }
            if videos.count > 6 {
                Button(showsAll ? "Show Fewer" : "Show All \(videos.count)") { showsAll.toggle() }.frame(minHeight: 44)
            }
        }
    }

    private func row(_ video: CarLink.CarVideo) -> some View {
        HStack(spacing: 12) {
            Button { Task { await link.watch(video) } } label: {
                HStack(spacing: 12) {
                    Image(systemName: link.watching?.id == video.id ? "play.circle.fill" : "play.circle").font(.title2).foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(video.name).foregroundStyle(tokens.colors.textPrimary).lineLimit(1)
                        Text(video.size.formatted(.byteCount(style: .file))).font(.footnote).foregroundStyle(tokens.colors.textSecondary)
                    }
                    Spacer()
                }
                .frame(minHeight: 44)
            }
            .buttonStyle(PressableRowStyle())
            .accessibilityHint("Plays on the car")
            if video.mine {
                Button { leaving = video } label: { Image(systemName: "trash").frame(minWidth: 44, minHeight: 44) }
                    .foregroundStyle(tokens.colors.textSecondary)
                    .accessibilityLabel("Delete \(video.name) from the car")
            }
        }
    }

    private func player(_ now: CarLink.Watching) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(now.name).font(.headline).foregroundStyle(tokens.colors.textPrimary).lineLimit(1)
            ProgressView(value: min(now.at, now.length), total: max(now.length, 1)).tint(accent)
                .accessibilityLabel("Place in the video")
            HStack {
                key("gobackward.10", "Back 10 seconds", .back)
                key(now.playing ? "pause.fill" : "play.fill", now.playing ? "Pause" : "Play", .toggle)
                key("goforward.10", "Ahead 10 seconds", .ahead)
                key("stop.fill", "Stop the video", .stop)
            }
        }
    }

    private func key(_ sign: String, _ name: String, _ button: CarLink.VideoButton) -> some View {
        Button { Task { await link.press(button) } } label: {
            Image(systemName: sign).font(.title3).frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.bordered)
        .tint(accent)
        .accessibilityLabel(name)
    }
}
