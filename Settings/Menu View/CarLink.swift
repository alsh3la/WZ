//
//  CarLink.swift
//  Menu tab: Car.
//
//  Sends covers and songs to Bluetooth+ on the car's Android unit, over this iPhone's hotspot or a
//  shared Wi-Fi network. The sound itself stays on Bluetooth, which can't carry pictures or files.
//
//  The car side is CarServer.java in alsh3la/AndroidCar:
//    GET  /hello                  -> {"app":"Bluetooth+"}
//    POST /pair?code=123456       -> {"token":"…"}   (the code is on the car's Setup page)
//    GET  /songs                  -> [{"name":"a.mp3","size":123}]
//    PUT  /songs?name=…           song file
//    PUT  /cover?title=…&artist=… JPEG
//  Everything after pairing carries "Authorization: Bearer <token>".
//

import Combine
import Network
import SwiftUI
import UIKit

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

    /// An answer from the car that isn't "OK".
    private struct Refused: Error { let status: Int }

    nonisolated static let port = 8787
    nonisolated static let serviceType = "_btplus._tcp"
    /// What Bluetooth+ plays.
    nonisolated static let playable: Set<String> = ["mp3", "m4a", "aac", "wav", "flac"]

    @Published private(set) var status: Status = .idle
    @Published private(set) var sending: Sending?
    @Published private(set) var onCar: [String: Int64] = [:]
    @Published var message: String?
    @Published var sendsCovers: Bool {
        didSet {
            UserDefaults.standard.set(sendsCovers, forKey: Keys.covers)
            if sendsCovers { sendCurrentCover() }
        }
    }

    private enum Keys {
        static let host = "CarLink.host"
        static let token = "CarLink.token"
        static let covers = "CarLink.covers"
    }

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
    private var coverTask: Task<Void, Never>?
    /// Covers the car already has, so a repeated song isn't sent again.
    private var sentCovers: Set<String> = []
    private var lastCoverSearch = Date.distantPast
    private var files: [URL: (name: String, size: Int64)] = [:]

    private init() {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.waitsForConnectivity = false
        c.connectionProxyDictionary = [:]     // the car is never behind a proxy
        session = URLSession(configuration: c)
        host = UserDefaults.standard.string(forKey: Keys.host)
        token = UserDefaults.standard.string(forKey: Keys.token)
        sendsCovers = UserDefaults.standard.object(forKey: Keys.covers) as? Bool ?? true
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
        let hotspot = (2...14).map { "172.20.10.\($0)" }
        for _ in 0..<3 {
            let found = await firstAnswering(announced + hotspot)
            if Task.isCancelled { return }
            if let found { return await reached(found) }
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return }
        }
        status = .notFound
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
            sendCurrentCover()
        } catch let r as Refused where r.status == 403 {
            message = "Wrong code. Check the car's Setup page, because the code can change."
        } catch {
            lost(error)
        }
    }

    func forget() {
        sendTask?.cancel()
        token = nil
        host = nil
        onCar = [:]
        sentCovers = []
        message = nil
        status = .idle
    }

    // MARK: Covers

    /// Called by the player with the cover of the song that just started.
    func playing(_ track: MusicTrack, cover: UIImage) {
        guard sendsCovers, isPaired else { return }
        let key = track.title + "\n" + track.artist
        guard !sentCovers.contains(key) else { return }
        coverTask?.cancel()
        coverTask = Task { [weak self] in
            guard let jpeg = await Self.jpeg(cover), let self, !Task.isCancelled else { return }
            for attempt in 0..<2 {
                do {
                    if self.host == nil { throw URLError(.cannotFindHost) }
                    _ = try await self.send("PUT", "/cover", ["title": track.title, "artist": track.artist], body: jpeg, timeout: 6)
                    self.sentCovers.insert(key)
                    return
                } catch let r as Refused {
                    if r.status == 401 { self.unpaired() }
                    return
                } catch {
                    // The car may have a new address. Away from the car this must not search at every song.
                    guard attempt == 0, !Task.isCancelled, self.lastCoverSearch.timeIntervalSinceNow < -60 else { return }
                    self.lastCoverSearch = Date()
                    await self.find()
                }
            }
        }
    }

    private func sendCurrentCover() {
        guard let track = MusicPlayerEngine.shared.current else { return }
        Task {
            if let image = await MusicArtworkStore.shared.image(for: track.url) { playing(track, cover: image) }
        }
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
        } catch let r as Refused where r.status == 401 {
            unpaired()
        } catch {
            lost(error)
        }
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
                guard let r = request("PUT", "/songs", ["name": name], timeout: 60) else { throw URLError(.badURL) }
                let progress = UploadProgress { [weak self] f in
                    Task { @MainActor in
                        guard let self, self.sending?.number == i + 1 else { return }
                        self.sending?.fraction = f
                    }
                }
                let (_, response) = try await session.upload(for: r, fromFile: track.url, delegate: progress)
                try Self.check(response)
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

    // MARK: Requests

    private func unpaired() {
        token = nil
        sentCovers = []
        onCar = [:]
        status = .needsCode
        message = "The car doesn't know this iPhone anymore. Enter the code again."
    }

    private func lost(_ error: Error) {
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

    private func send(_ method: String, _ path: String, _ query: [String: String],
                      body: Data? = nil, timeout: TimeInterval = 20) async throws -> Data {
        guard let r = request(method, path, query, timeout: timeout) else { throw URLError(.badURL) }
        let (data, response) = body == nil ? try await session.data(for: r) : try await session.upload(for: r, from: body!)
        try Self.check(response)
        return data
    }

    private static func check(_ response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 { throw Refused(status: status) }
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
    @ObservedObject private var link = CarLink.shared
    @ObservedObject private var library = MusicLibrary.shared

    @State private var code = ""
    @State private var address = ""
    @State private var selected: Set<URL> = []
    @State private var confirmForget = false
    @FocusState private var focused: Bool

    private var accent: Color { accentManager.current.accent }

    private var songs: [MusicTrack] {
        library.tracks.filter { $0.url.isFileURL && CarLink.playable.contains($0.url.pathExtension.lowercased()) }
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
                if link.status == .connected {
                    covers
                    songSection
                } else {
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

    // MARK: Covers

    private var covers: some View {
        Toggle(isOn: $link.sendsCovers) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Send covers").font(.headline).foregroundStyle(tokens.colors.textPrimary)
                Text("Shows the cover of the song you play in Grim's Music tab on the car's screen.")
                    .font(.footnote)
                    .foregroundStyle(tokens.colors.textSecondary)
            }
        }
        .tint(accent)
        .menuCardStyle()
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
