//
//  ExtensionLink.swift
//  Grim
//
//  Created by rs on 14/10/2026.
//


//
//  RSExtensionBridge.swift
//  Two-way bridge + setup screen for the "Send to RS Infinity" Chrome extension.
//
//  ── Computer → phone ───────────────────────────────────────────────────────
//    PATH A  Wi-Fi   ws://<phone-ip>:<port>   { type:"open", url, title, passcode }
//                    ← { type:"connected" } on connect, then { type:"ack", url }
//                      or { type:"error", message } ("Unauthorized" for a bad passcode)
//    PATH C  Cloud   POST <worker>/send?passcode=…   (extension → relay)
//                    GET  <worker>/poll?passcode=…   (this file polls)
//                    ← { ok, pending, url?, title? }
//    QR      RSinfinity://open?url=…&title=…         (handled by handleDeepLink)
//
//  ── Phone → computer  (sendToPC) ───────────────────────────────────────────
//    PATH A  The extension keeps a WebSocket open to this server and subscribes:
//              ← { type:"connected" }
//              → { type:"subscribe", passcode }      ← { type:"subscribed" }
//            sendToPC pushes { type:"open", url, title } to every subscriber and
//            waits (≤ 2 s) for the browser's { type:"ack", url }. A { type:"ping" }
//            goes out every 20 s to keep Chrome's service worker alive.
//    PATH C  No ack within 2 s (or nobody subscribed) → POST <worker>/push?passcode=…
//            body { url, title }; the extension pulls GET /pull every ~30 s.
//
//  Every accepted incoming link is queued here and opened by BrowserViewModel in a new tab.
//
//  Info.plist: add NSLocalNetworkUsageDescription, e.g.
//    "Receive pages sent from your computer's browser extension."
//  The Wi-Fi server only runs while the app is in the foreground (iOS suspends it
//  in the background), so phone → computer over Wi-Fi also needs the app open;
//  the cloud relay works from anywhere the app can make an HTTPS request.
//

import SwiftUI
import Combine
import Network
import UIKit

// MARK: - Model

struct ExtensionLink: Identifiable {
    enum Source: String { case wifi = "Wi-Fi", cloud = "Cloud", qr = "QR", test = "Test" }

    let id = UUID()
    let url: URL
    let title: String
    let source: Source
    let date = Date()
}

// MARK: - Bridge

final class ExtensionBridge: ObservableObject {
    static let shared = ExtensionBridge()

    enum WifiState: Equatable {
        case off, starting, listening, failed(String)
    }
    enum CloudState: Equatable {
        case off, checking, online, unauthorized, unreachable
    }
    /// How a page sent to the computer travelled.
    enum PCSendResult: Equatable {
        case lan, cloud, failed(String)
    }

    // Config (persisted)
    @Published var passcode: String { didSet { defaults.set(passcode, forKey: Keys.passcode) } }
    @Published var port: Int { didSet { defaults.set(port, forKey: Keys.port) } }
    @Published var workerURL: String { didSet { defaults.set(workerURL, forKey: Keys.worker) } }

    // Live state
    @Published private(set) var wifiState: WifiState = .off
    @Published private(set) var cloudState: CloudState = .off
    @Published private(set) var lastLink: ExtensionLink?
    @Published private(set) var receivedCount = 0
    @Published private(set) var localIP: String?
    /// Browsers currently connected over Wi-Fi and listening for pages from this phone.
    @Published private(set) var pcCount = 0

    /// Fires on the main thread for every accepted link.
    let incoming = PassthroughSubject<ExtensionLink, Never>()
    /// Links that arrived while no browser was open to take them.
    private(set) var pending: [ExtensionLink] = []

    static let defaultPort = 7676

    private enum Keys {
        static let passcode = "ext.passcode"
        static let port = "ext.port"
        static let worker = "ext.worker"
    }

    private let defaults = UserDefaults.standard
    private let server = ExtensionWSServer()
    private var poller: ExtensionCloudPoller?
    private var failures: [Date] = []
    private var ackedURLs = Set<String>()
    private var cancellables = Set<AnyCancellable>()
    private var isForeground = true

    private init() {
        let d = UserDefaults.standard
        passcode = d.string(forKey: Keys.passcode) ?? Self.makePasscode()
        port = d.object(forKey: Keys.port) as? Int ?? Self.defaultPort
        workerURL = d.string(forKey: Keys.worker) ?? ""
        d.set(passcode, forKey: Keys.passcode)

        server.onState = { [weak self] state in
            switch state {
            case .starting: self?.wifiState = .starting
            case .listening: self?.wifiState = .listening
            case .failed(let message): self?.wifiState = .failed(message)
            case .stopped: self?.wifiState = .off
            }
        }
        server.handle = { [weak self] message in
            self?.handleWiFi(message) ?? ["type": "error", "message": "Unavailable"]
        }
        server.authorize = { [weak self] code in
            self?.authorizeSubscriber(code) ?? false
        }
        server.onSubscribers = { [weak self] count in
            self?.pcCount = count
        }
        server.onAck = { [weak self] url in
            self?.ackedURLs.insert(url)
        }

        BrowserSettingsStore.shared.$extensionEnabled
            .removeDuplicates()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.apply() } }
            .store(in: &cancellables)

        let nc = NotificationCenter.default
        nc.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in self?.isForeground = false; self?.apply() }
            .store(in: &cancellables)
        nc.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in self?.isForeground = true; self?.apply() }
            .store(in: &cancellables)
    }

    /// Touching `shared` is enough to start; this just makes the intent explicit.
    func activate() {}

    var isEnabled: Bool { BrowserSettingsStore.shared.extensionEnabled }

    var summary: String {
        guard isEnabled else { return "Off" }
        switch wifiState {
        case .listening:
            let ip = localIP ?? Self.localIPAddress()
            return ip.map { "Listening · \($0):\(port)" } ?? "Listening on port \(port)"
        case .starting: return "Starting…"
        case .failed(let m): return "Error · \(m)"
        case .off: return "Starting…"
        }
    }

    // MARK: Start / stop

    /// Brings the server and poller in line with the enabled flag and app state.
    func apply() {
        refreshLocalIP()
        guard isEnabled, isForeground else {
            server.stop()
            stopPoller()
            wifiState = .off
            cloudState = .off
            return
        }
        server.start(port: UInt16(clamping: port))
        restartPoller()
    }

    /// Call after changing port or worker URL.
    func restart() {
        server.stop()
        stopPoller()
        apply()
    }

    func refreshLocalIP() { localIP = Self.localIPAddress() }

    func regeneratePasscode() { passcode = Self.makePasscode() }

    // MARK: Cloud relay (computer → phone)

    private func restartPoller() {
        stopPoller()
        let worker = workerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !worker.isEmpty else { cloudState = .off; return }
        cloudState = .checking
        let p = ExtensionCloudPoller(
            config: { [weak self] in (self?.workerURL ?? "", self?.passcode ?? "") },
            onResult: { [weak self] result in self?.handleCloud(result) }
        )
        poller = p
        p.start()
    }

    private func stopPoller() {
        poller?.stop()
        poller = nil
    }

    private func handleCloud(_ result: ExtensionCloudPoller.Result) {
        switch result {
        case .idle: cloudState = .online
        case .unauthorized: cloudState = .unauthorized
        case .unreachable: cloudState = .unreachable
        case .link(let raw, let title):
            cloudState = .online
            if let url = Self.safeURL(raw) {
                deliver(ExtensionLink(url: url, title: title ?? url.host ?? raw, source: .cloud))
            }
        }
    }

    // MARK: Wi-Fi (computer → phone)

    private func handleWiFi(_ message: [String: Any]) -> [String: Any] {
        guard (message["type"] as? String) == "open" else {
            return ["type": "error", "message": "Unsupported message"]
        }
        failures.removeAll { Date().timeIntervalSince($0) > 60 }
        if failures.count >= 5 { return ["type": "error", "message": "Too many attempts"] }

        guard let sent = message["passcode"] as? String, !passcode.isEmpty, sent == passcode else {
            failures.append(Date())
            return ["type": "error", "message": "Unauthorized"]
        }
        guard let raw = message["url"] as? String, let url = Self.safeURL(raw) else {
            return ["type": "error", "message": "Invalid URL"]
        }
        let title = (message["title"] as? String) ?? url.host ?? raw

        // The extension's "Test connection" button sends this; acknowledge, don't open it.
        if raw == "http://localhost/test" && title == "Connection Test" {
            return ["type": "ack", "url": raw]
        }

        deliver(ExtensionLink(url: url, title: title, source: .wifi))
        return ["type": "ack", "url": url.absoluteString]
    }

    /// Passcode check for a browser that wants to receive pages. Shares the
    /// 5-failures-per-minute limit with `handleWiFi`.
    private func authorizeSubscriber(_ code: String) -> Bool {
        failures.removeAll { Date().timeIntervalSince($0) > 60 }
        if failures.count >= 5 { return false }
        guard !passcode.isEmpty, code == passcode else {
            failures.append(Date())
            return false
        }
        return true
    }

    // MARK: Phone → computer

    /// Sends a page to the computer's browser, where it opens in a new tab.
    ///
    /// 1. Wi-Fi: pushed to every connected browser; counts as delivered once one acks (≤ 2 s).
    /// 2. Otherwise the cloud relay (`POST /push`), which the extension drains within ~30 s.
    ///
    /// Call from the share button / menu of the in-app browser:
    ///     Task { _ = await ExtensionBridge.shared.sendToPC(url, title: pageTitle) }
    @MainActor
    func sendToPC(_ url: URL, title: String? = nil) async -> PCSendResult {
        guard Self.safeURL(url.absoluteString) != nil else { return .failed("Not a web link") }
        let link = url.absoluteString
        let name = title ?? url.host ?? link

        ackedURLs.remove(link)
        let subscribers = server.broadcast(["type": "open", "url": link, "title": name])

        if subscribers > 0 {
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if ackedURLs.remove(link) != nil { return .lan }
            }
        }

        let worker = workerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !worker.isEmpty else {
            return .failed(subscribers > 0
                           ? "The computer didn't respond"
                           : "No computer connected, and no Worker URL set")
        }
        let pushed = await Self.push(worker: worker, passcode: passcode, url: url, title: name)
        return pushed ? .cloud : .failed("Cloud relay unreachable")
    }

    private static func push(worker: String, passcode: String, url: URL, title: String) async -> Bool {
        let base = worker.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !passcode.isEmpty,
              var components = URLComponents(string: base + "/push"),
              components.scheme == "https" else { return false }
        components.queryItems = [URLQueryItem(name: "passcode", value: passcode)]
        guard let endpoint = components.url else { return false }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["url": url.absoluteString, "title": title])

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            return (response as? HTTPURLResponse)?.statusCode == 200 && (json?["ok"] as? Bool) == true
        } catch {
            return false
        }
    }

    // MARK: Delivery

    func deliver(_ link: ExtensionLink) {
        lastLink = link
        receivedCount += 1
        pending.append(link)
        incoming.send(link)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    func consume(_ id: UUID) { pending.removeAll { $0.id == id } }

    func drainPending() -> [ExtensionLink] {
        let all = pending
        pending.removeAll()
        return all
    }

    /// RSinfinity://open?url=…&title=…  (the extension's QR code).
    /// Wire this from `.onOpenURL`; the scheme must be registered in Info.plist.
    @discardableResult
    func handleDeepLink(_ link: URL) -> Bool {
        guard link.scheme?.lowercased() == "rsinfinity", link.host?.lowercased() == "open",
              let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems,
              let raw = items.first(where: { $0.name == "url" })?.value,
              let url = Self.safeURL(raw) else { return false }
        let title = items.first(where: { $0.name == "title" })?.value
        deliver(ExtensionLink(url: url, title: (title?.isEmpty == false ? title! : url.host ?? raw), source: .qr))
        return true
    }

    func sendTestLink() {
        guard let url = URL(string: "https://example.com") else { return }
        deliver(ExtensionLink(url: url, title: "Example Domain", source: .test))
    }

    // MARK: Helpers

    /// Only plain web links are ever opened (no javascript:, file:, data:, custom schemes).
    static func safeURL(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    private static func makePasscode() -> String {
        String(format: "%06d", Int.random(in: 0...999_999))
    }

    /// The phone's Wi-Fi IPv4 address (en0), falling back to any other private IPv4.
    static func localIPAddress() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }

        var wifi: String?
        var other: String?
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  (ifa.ifa_flags & UInt32(IFF_UP)) != 0, (ifa.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if String(cString: ifa.ifa_name) == "en0" { wifi = ip } else if other == nil { other = ip }
        }
        return wifi ?? other
    }
}

// MARK: - WebSocket server (Wi-Fi path)

final class ExtensionWSServer {
    enum State { case stopped, starting, listening, failed(String) }

    var onState: ((State) -> Void)?
    /// Receives the decoded client frame, returns the frame to answer with.
    var handle: (([String: Any]) -> [String: Any])?
    /// Checks the passcode of a browser that wants to receive pages.
    var authorize: ((String) -> Bool)?
    /// Called with the number of subscribed browsers whenever it changes.
    var onSubscribers: ((Int) -> Void)?
    /// A subscribed browser confirmed it opened a page (url as sent).
    var onAck: ((String) -> Void)?

    private var listener: NWListener?
    private var connections: [NWConnection] = []
    /// Browsers that sent a valid `subscribe`; their sockets stay open.
    private var subscribers: [NWConnection] = []
    private var keepAlive: Timer?
    private var activePort: UInt16?

    func start(port: UInt16) {
        if listener != nil, activePort == port { return }
        stop()

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            onState?(.failed("Invalid port")); return
        }
        let params = NWParameters.tcp
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)

        do {
            let l = try NWListener(using: params, on: nwPort)
            l.stateUpdateHandler = { [weak self, weak l] state in
                switch state {
                case .ready: self?.onState?(.listening)
                case .failed(let error):
                    self?.onState?(.failed(error.localizedDescription))
                    l?.cancel()
                    self?.listener = nil
                    self?.activePort = nil
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener = l
            activePort = port
            onState?(.starting)
            l.start(queue: .main)

            // Chrome keeps the extension's service worker alive only while traffic flows.
            keepAlive?.invalidate()
            keepAlive = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
                self?.broadcast(["type": "ping"])
            }
        } catch {
            onState?(.failed(error.localizedDescription))
        }
    }

    func stop() {
        keepAlive?.invalidate()
        keepAlive = nil
        listener?.cancel()
        listener = nil
        activePort = nil
        connections.forEach { $0.cancel() }
        connections.removeAll()
        if !subscribers.isEmpty {
            subscribers.removeAll()
            onSubscribers?(0)
        }
        onState?(.stopped)
    }

    /// Sends a frame to every subscribed browser. Returns how many it was handed to.
    @discardableResult
    func broadcast(_ frame: [String: Any]) -> Int {
        let targets = subscribers
        targets.forEach { send(frame, on: $0) }
        return targets.count
    }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                self.send(["type": "connected"], on: connection)
                self.receive(on: connection)
            case .failed, .cancelled:
                self.connections.removeAll { $0 === connection }
                if self.subscribers.contains(where: { $0 === connection }) {
                    self.subscribers.removeAll { $0 === connection }
                    self.onSubscribers?(self.subscribers.count)
                }
            default: break
            }
        }
        connection.start(queue: .main)
        // A one-shot request finishes in milliseconds; don't let idle sockets pile up.
        // Subscribed browsers are meant to stay connected.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self, weak connection] in
            guard let self, let connection else { return }
            if !self.subscribers.contains(where: { $0 === connection }) { connection.cancel() }
        }
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            if error != nil { connection.cancel(); return }

            let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            switch meta?.opcode {
            case .text:
                guard let data,
                      let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    self.send(["type": "error", "message": "Bad request"], on: connection, closeAfter: true)
                    return
                }
                let isSubscriber = self.subscribers.contains { $0 === connection }

                switch frame["type"] as? String {
                case "subscribe":
                    if self.authorize?(frame["passcode"] as? String ?? "") == true {
                        if !isSubscriber { self.subscribers.append(connection) }
                        self.onSubscribers?(self.subscribers.count)
                        self.send(["type": "subscribed"], on: connection)
                        self.receive(on: connection)
                    } else {
                        self.send(["type": "error", "message": "Unauthorized"], on: connection, closeAfter: true)
                    }

                case "ack" where isSubscriber:
                    self.onAck?(frame["url"] as? String ?? "")
                    self.receive(on: connection)

                default:
                    if isSubscriber {
                        self.receive(on: connection)        // ignore anything else, stay subscribed
                    } else {
                        let reply = self.handle?(frame) ?? ["type": "error", "message": "Unavailable"]
                        self.send(reply, on: connection, closeAfter: true)
                    }
                }

            case .close:
                connection.cancel()
            default:
                self.receive(on: connection)
            }
        }
    }

    private func send(_ frame: [String: Any], on connection: NWConnection, closeAfter: Bool = false) {
        guard let data = try? JSONSerialization.data(withJSONObject: frame) else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "frame", metadata: [meta])
        connection.send(content: data, contentContext: context, isComplete: true,
                        completion: .contentProcessed { [weak connection] _ in
            if closeAfter { connection?.cancel() }
        })
    }
}

// MARK: - Cloud relay poller

final class ExtensionCloudPoller {
    enum Result {
        case idle, unauthorized, unreachable
        case link(url: String, title: String?)
    }

    private let config: () -> (worker: String, passcode: String)
    private let onResult: (Result) -> Void
    private var task: Task<Void, Never>?

    init(config: @escaping () -> (worker: String, passcode: String),
         onResult: @escaping (Result) -> Void) {
        self.config = config
        self.onResult = onResult
    }

    func start() {
        task = Task { [weak self] in
            var idleStreak = 0
            while !Task.isCancelled {
                guard let self else { return }
                let (worker, passcode) = self.config()
                let result = await Self.poll(worker: worker, passcode: passcode)
                if Task.isCancelled { return }
                await MainActor.run { self.onResult(result) }

                // Back off while nothing arrives: 3 s → 6 s after ~1 min → 10 s after ~4 min.
                let delay: UInt64
                switch result {
                case .link:
                    idleStreak = 0
                    delay = 300_000_000                    // drain the queue quickly
                case .idle:
                    idleStreak += 1
                    delay = idleStreak < 20 ? 3_000_000_000 : idleStreak < 60 ? 6_000_000_000 : 10_000_000_000
                case .unauthorized:
                    delay = 10_000_000_000
                case .unreachable:
                    delay = 5_000_000_000
                }
                try? await Task.sleep(nanoseconds: delay)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private static func poll(worker: String, passcode: String) async -> Result {
        let base = worker.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !passcode.isEmpty,
              var components = URLComponents(string: base + "/poll"),
              components.scheme == "https" else { return .unreachable }
        components.queryItems = [URLQueryItem(name: "passcode", value: passcode)]
        guard let url = components.url else { return .unreachable }

        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.cachePolicy = .reloadIgnoringLocalCacheData

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            if (response as? HTTPURLResponse)?.statusCode == 401 || (json["error"] as? String) == "Unauthorized" {
                return .unauthorized
            }
            guard (json["ok"] as? Bool) != false else { return .unreachable }
            if (json["pending"] as? Bool) == true, let raw = json["url"] as? String {
                return .link(url: raw, title: json["title"] as? String)
            }
            return .idle
        } catch {
            return .unreachable
        }
    }
}

// MARK: - Setup screen

private enum XT {
    static let cyan = Color(red: 0.36, green: 0.82, blue: 0.98)
    static let violet = Color(red: 0.62, green: 0.5, blue: 0.98)
    static let green = Color(red: 0.30, green: 0.80, blue: 0.50)
    static let red = Color(red: 0.90, green: 0.33, blue: 0.31)
    static let orange = Color(red: 0.98, green: 0.65, blue: 0.25)
    static let card = Color(red: 0.063, green: 0.063, blue: 0.075)
    static let stroke = Color.white.opacity(0.08)
    static let secondary = Color.white.opacity(0.5)
    static let tertiary = Color.white.opacity(0.3)
    static let gradient = LinearGradient(colors: [cyan, violet], startPoint: .topLeading, endPoint: .bottomTrailing)
}

struct ExtensionSetupView: View {
    @ObservedObject private var bridge = ExtensionBridge.shared
    @ObservedObject private var store = BrowserSettingsStore.shared

    @State private var portText = ""
    @State private var workerText = ""
    @State private var showPasscode = false
    @State private var copied: String?
    @State private var pcResult: String?
    @State private var pcSending = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                statusCard
                pairingCard
                wifiCard
                cloudCard
                sendToPCCard
                lastReceivedCard
                installCard
            }
            .padding(16)
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle("Extension Setup")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .preferredColorScheme(.dark)
        .onAppear {
            portText = String(bridge.port)
            workerText = bridge.workerURL
            bridge.refreshLocalIP()
        }
    }

    // MARK: Cards

    private var statusCard: some View {
        card {
            HStack(spacing: 14) {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 44, height: 44)
                    .background(XT.gradient)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Send to RS Infinity")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.white)
                    Text(bridge.summary)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(XT.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: $store.extensionEnabled)
                    .labelsHidden()
                    .tint(XT.violet)
            }
            .padding(14)
        }
    }

    private var pairingCard: some View {
        section("PAIR THE EXTENSION", footer: "Enter these in the extension's Options page. The passcode must match exactly.") {
            valueRow("iPhone IP", bridge.localIP ?? "Not on Wi-Fi", copyable: bridge.localIP != nil)
            divider
            valueRow("Port", String(bridge.port), copyable: true)
            divider
            HStack(spacing: 10) {
                Text("Passcode")
                    .font(.system(size: 15)).foregroundColor(.white)
                Spacer(minLength: 8)
                Group {
                    if showPasscode {
                        TextField("Passcode", text: $bridge.passcode)
                    } else {
                        SecureField("Passcode", text: $bridge.passcode)
                    }
                }
                .font(.system(size: 15, design: .monospaced))
                .multilineTextAlignment(.trailing)
                .foregroundColor(XT.cyan)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                Button { showPasscode.toggle() } label: {
                    Image(systemName: showPasscode ? "eye.slash" : "eye").foregroundColor(XT.secondary)
                }
                Button { copy(bridge.passcode, key: "Passcode") } label: {
                    Image(systemName: "doc.on.doc").foregroundColor(XT.secondary)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            divider
            actionRow("New Random Passcode", symbol: "arrow.triangle.2.circlepath") {
                bridge.regeneratePasscode()
            }
        }
        .overlay(alignment: .topTrailing) {
            if let copied {
                Text("\(copied) copied")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(XT.green)
                    .padding(.trailing, 4)
                    .transition(.opacity)
            }
        }
    }

    private var wifiCard: some View {
        section("WI-FI", footer: "Phone and computer must be on the same network. If the extension can't connect, check Settings › Privacy › Local Network.") {
            HStack {
                statusDot(wifiColor)
                Text(wifiLabel).font(.system(size: 14)).foregroundColor(.white)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            divider
            HStack(spacing: 10) {
                Text("Port").font(.system(size: 15)).foregroundColor(.white)
                Spacer()
                TextField("7676", text: $portText)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .font(.system(size: 15, design: .monospaced))
                    .foregroundColor(XT.cyan)
                    .frame(width: 80)
                if portText != String(bridge.port) {
                    Button("Apply") {
                        if let p = Int(portText), (1024...65535).contains(p) {
                            bridge.port = p
                            bridge.restart()
                        } else {
                            portText = String(bridge.port)
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(XT.violet)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
        }
    }

    private var cloudCard: some View {
        section("CLOUD RELAY (OPTIONAL)", footer: "Works when the computer and phone aren't on the same network. Needs your Worker URL (https). The app polls it while open.") {
            HStack {
                statusDot(cloudColor)
                Text(cloudLabel).font(.system(size: 14)).foregroundColor(.white)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            divider
            HStack(spacing: 10) {
                TextField("https://your-worker.workers.dev", text: $workerText)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(.white)
                    .onSubmit(applyWorker)
                if workerText != bridge.workerURL {
                    Button("Apply", action: applyWorker)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(XT.violet)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
        }
    }

    private var sendToPCCard: some View {
        section("SEND TO COMPUTER",
                footer: "Pages you send open in a new Chrome tab. Instant over Wi-Fi while the extension is connected; otherwise through the cloud relay (up to ~30 s).") {
            HStack {
                statusDot(bridge.pcCount > 0 ? XT.green : XT.tertiary)
                Text(bridge.pcCount > 0
                     ? "Computer connected over Wi-Fi"
                     : "No computer connected over Wi-Fi")
                    .font(.system(size: 14)).foregroundColor(.white)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            divider
            actionRow(pcSending ? "Sending…" : "Send Test Page to Computer", symbol: "desktopcomputer") {
                guard !pcSending, let url = URL(string: "https://example.com") else { return }
                pcSending = true
                pcResult = nil
                Task {
                    let result = await bridge.sendToPC(url, title: "Example Domain")
                    switch result {
                    case .lan: pcResult = "Opened on your computer (Wi-Fi)"
                    case .cloud: pcResult = "Queued via cloud — arrives within ~30 s"
                    case .failed(let message): pcResult = message
                    }
                    pcSending = false
                }
            }
            if let pcResult {
                divider
                Text(pcResult)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(XT.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
        }
    }

    private var lastReceivedCard: some View {
        section("LAST RECEIVED", footer: nil) {
            if let link = bridge.lastLink {
                VStack(alignment: .leading, spacing: 4) {
                    Text(link.title).font(.system(size: 14, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                    Text(link.url.absoluteString).font(.system(size: 11, design: .monospaced)).foregroundColor(XT.secondary).lineLimit(2)
                    Text("\(link.source.rawValue) · \(link.date.formatted(date: .omitted, time: .standard)) · \(bridge.receivedCount) total")
                        .font(.system(size: 10, design: .monospaced)).foregroundColor(XT.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            } else {
                Text("Nothing received yet")
                    .font(.system(size: 13)).foregroundColor(XT.tertiary)
                    .padding(14)
            }
            divider
            actionRow("Send Test Link to Browser", symbol: "paperplane.fill") { bridge.sendTestLink() }
        }
    }

    private var installCard: some View {
        section("INSTALL THE EXTENSION", footer: "Default shortcut: Ctrl+Shift+Z sends the current tab instantly. Needs Chrome 116 or newer to receive pages from this phone.") {
            VStack(alignment: .leading, spacing: 8) {
                step(1, "Open chrome://extensions and turn on Developer mode.")
                step(2, "Click Load unpacked and choose the RS-chrome-extension folder.")
                step(3, "Open the extension's Options and enter the IP, port and passcode above.")
                step(4, "Press Test connection, then send any page.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
    }

    // MARK: Pieces

    private func applyWorker() {
        let cleaned = workerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.isEmpty || cleaned.lowercased().hasPrefix("https://") else {
            workerText = bridge.workerURL
            return
        }
        workerText = cleaned
        bridge.workerURL = cleaned
        bridge.restart()
    }

    private func copy(_ value: String, key: String) {
        UIPasteboard.general.string = value
        withAnimation { copied = key }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            withAnimation { if copied == key { copied = nil } }
        }
    }

    private func valueRow(_ title: String, _ value: String, copyable: Bool) -> some View {
        HStack {
            Text(title).font(.system(size: 15)).foregroundColor(.white)
            Spacer()
            Text(value).font(.system(size: 15, design: .monospaced)).foregroundColor(XT.cyan)
            if copyable {
                Button { copy(value, key: title) } label: {
                    Image(systemName: "doc.on.doc").foregroundColor(XT.secondary)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    private func actionRow(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                Text(title).font(.system(size: 15, weight: .medium))
                Spacer()
            }
            .foregroundColor(XT.violet)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .frame(width: 20, height: 20)
                .background(XT.gradient)
                .clipShape(Circle())
            Text(text).font(.system(size: 13)).foregroundColor(XT.secondary)
        }
    }

    private func statusDot(_ color: Color) -> some View {
        Circle().fill(color).frame(width: 8, height: 8)
    }

    private var divider: some View {
        Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1).padding(.leading, 14)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(XT.card)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(XT.stroke, lineWidth: 1))
    }

    private func section<Content: View>(_ title: String, footer: String?, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(XT.gradient)
                .tracking(1.2)
                .padding(.leading, 6)
            card(content)
            if let footer {
                Text(footer)
                    .font(.system(size: 12))
                    .foregroundColor(XT.tertiary)
                    .padding(.horizontal, 6)
            }
        }
    }

    // MARK: Status text

    private var wifiColor: Color {
        guard store.extensionEnabled else { return XT.tertiary }
        switch bridge.wifiState {
        case .listening: return XT.green
        case .starting: return XT.orange
        case .failed: return XT.red
        case .off: return XT.tertiary
        }
    }

    private var wifiLabel: String {
        guard store.extensionEnabled else { return "Off — turn the extension on above" }
        switch bridge.wifiState {
        case .listening: return "Listening on port \(bridge.port)"
        case .starting: return "Starting…"
        case .failed(let m): return "Failed: \(m)"
        case .off: return "Stopped"
        }
    }

    private var cloudColor: Color {
        guard store.extensionEnabled else { return XT.tertiary }
        switch bridge.cloudState {
        case .online: return XT.green
        case .checking: return XT.orange
        case .unauthorized, .unreachable: return XT.red
        case .off: return XT.tertiary
        }
    }

    private var cloudLabel: String {
        guard store.extensionEnabled else { return "Off — turn the extension on above" }
        switch bridge.cloudState {
        case .online: return "Relay reachable"
        case .checking: return "Checking…"
        case .unauthorized: return "Passcode rejected by the relay"
        case .unreachable: return "Relay unreachable"
        case .off: return "No Worker URL set"
        }
    }
}
