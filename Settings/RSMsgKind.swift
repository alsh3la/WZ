//
//  RSMsgKind.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//


//
//  RSChat.swift
//  Grim
//
//  Menu → RS Chat. Local-network chat + file sharing, rebuilt in SwiftUI on the
//  Menu design tokens + Accent Theme (iOS 18.5+).
//
//  • Wire format is unchanged (4-byte length frames, HELLO| / TYPING| / JSON RSMsg,
//    UDP beacon on :47821, TCP on :47822) so it still talks to older RS Chat builds.
//  • Files received/sent live in Application Support (RSChatFileBridge.rsChatFolder);
//    "Save to Library" copies them into the Library (FileManager.swift) — either the
//    "RS Chat" folder or any folder picked with LibraryMovePicker.
//  • Attach → "From Library" browses the Library with LibraryStore.
//  • Viewing uses Quick Look (images, PDF, video, docs) + a built-in text viewer.
//  • QR connect uses VisionKit's DataScannerViewController
//    (needs NSCameraUsageDescription in Info.plist — see Grim-Info.plist).
//

import SwiftUI
import Observation
import PhotosUI
import QuickLook
import QuickLookThumbnailing
import VisionKit
import Network
import Darwin
import UniformTypeIdentifiers
import CoreImage.CIFilterBuiltins

// MARK: - Message model (wire-compatible)

enum RSMsgKind: String, Codable { case text, image, file, system, typing }

struct RSMsg: Codable, Identifiable, Equatable {
    let id: String
    let senderID: String
    let senderName: String
    let kind: RSMsgKind
    /// text → message text · file/image → local path on this device (never the sender's)
    var body: String?
    let fileName: String?
    let fileSize: Int?
    /// Only present on the wire; stripped to disk on receive.
    var fileData: Data?
    let ts: Double

    // Reply threading (nil for regular messages)
    var replyToID:     String? = nil
    var replyToBody:   String? = nil
    var replyToSender: String? = nil

    var date: Date { Date(timeIntervalSince1970: ts) }
}

struct RSPeerInfo: Identifiable, Equatable {
    let id: String
    let name: String
    let ip: String
}

enum RSChatEvent: Sendable {
    case received(RSMsg)
    case peerJoined(String)
    case peerLeft(String)
    case peersChanged([RSPeerInfo])
    case typing(String, Bool)
}

// MARK: - Engine

/// All peer state is confined to `nwQueue`; UDP state to `udpQueue`.
/// Events are delivered on the main queue through `onEvent`.
final class RSChatEngine: @unchecked Sendable {
    static let shared = RSChatEngine()
    var onEvent: (@Sendable (RSChatEvent) -> Void)?

    var displayName: String {
        get { UserDefaults.standard.string(forKey: "RSChat.name") ?? "RS Chat" }
        set { UserDefaults.standard.set(newValue, forKey: "RSChat.name") }
    }

    let localID: String = {
        if let s = UserDefaults.standard.string(forKey: "RSChat.id") { return s }
        let s = String(UUID().uuidString.prefix(8).lowercased())
        UserDefaults.standard.set(s, forKey: "RSChat.id")
        return s
    }()

    private final class Peer {
        var id: String
        var name: String
        let ip: String
        var conn: NWConnection?
        var recvBuf = Data()
        var isConnected = false
        var helloDone = false
        init(id: String, name: String, ip: String) { self.id = id; self.name = name; self.ip = ip }
    }

    private var peers: [String: Peer] = [:]          // nwQueue
    private var listener: NWListener?                 // nwQueue
    private var udpSock: Int32 = -1                   // udpQueue
    private var udpSrc: DispatchSourceRead?           // udpQueue
    private var beaconTimer: DispatchSourceTimer?     // udpQueue
    private(set) var isRunning = false                // main thread

    private let tcpPort: UInt16 = 47822
    private let udpPort: UInt16 = 47821
    private let maxFrame = 512 * 1024 * 1024
    private let nwQueue  = DispatchQueue(label: "rschat.nw",  qos: .userInitiated)
    private let udpQueue = DispatchQueue(label: "rschat.udp", qos: .userInitiated)

    // MARK: Start / stop

    func start() {
        guard !isRunning else { return }
        isRunning = true
        nwQueue.async { self.startNWListener() }
        startUDP()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        udpQueue.async { [self] in
            beaconTimer?.cancel(); beaconTimer = nil
            udpSrc?.cancel(); udpSrc = nil          // cancel handler closes the fd
            udpSock = -1
        }
        nwQueue.async { [self] in
            listener?.cancel(); listener = nil
            peers.values.forEach { $0.conn?.cancel() }
            peers.removeAll()
        }
    }

    // MARK: Public API

    func send(_ msg: RSMsg) {
        nwQueue.async { [self] in
            guard let data = try? JSONEncoder().encode(msg) else { return }
            peers.values.filter(\.isConnected).forEach { sendFrame(data, peer: $0) }
        }
    }

    func sendTyping(_ isTyping: Bool) {
        nwQueue.async { [self] in
            let str = "TYPING|\(localID)|\(displayName)|\(isTyping ? "1" : "0")"
            guard let d = str.data(using: .utf8) else { return }
            peers.values.filter(\.isConnected).forEach { sendFrame(d, peer: $0) }
        }
    }

    func connectManually(ip: String) {
        nwQueue.async { [self] in openConnection(to: ip, knownID: nil, knownName: nil) }
    }

    func disconnect(ip: String) {
        nwQueue.async { [self] in
            if let p = peers.values.first(where: { $0.ip == ip || $0.id == ip }) { dropPeer(p) }
        }
    }

    // MARK: Listener

    private func startNWListener() {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        do {
            listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: tcpPort)!)
        } catch {
            print("[RSChat] Listener error: \(error)"); return
        }
        listener?.newConnectionHandler = { [weak self] conn in self?.acceptConnection(conn) }
        listener?.start(queue: nwQueue)
    }

    private func acceptConnection(_ conn: NWConnection) {
        var ip = ""
        if case .hostPort(let host, _) = conn.endpoint {
            ip = "\(host)"
            if let pct = ip.firstIndex(of: "%") { ip = String(ip[..<pct]) }
        }
        let peer: Peer
        if let existing = peers.values.first(where: { $0.ip == ip }) {
            peer = existing
        } else {
            peer = Peer(id: ip, name: ip, ip: ip); peers[ip] = peer
        }
        if let old = peer.conn, old !== conn { peer.conn = nil; old.cancel() }
        attach(conn, to: peer)
    }

    private func openConnection(to ip: String, knownID: String?, knownName: String?) {
        let pid = knownID ?? ip
        if let ex = peers[pid], ex.isConnected { return }
        if peers.values.contains(where: { $0.ip == ip && $0.isConnected }) { return }
        let conn = NWConnection(host: NWEndpoint.Host(ip),
                                port: NWEndpoint.Port(rawValue: tcpPort)!, using: .tcp)
        let peer = Peer(id: pid, name: knownName ?? ip, ip: ip)
        peers[pid] = peer
        attach(conn, to: peer)
    }

    /// Shared by inbound and outbound connections.
    private func attach(_ conn: NWConnection, to peer: Peer) {
        peer.conn = conn
        conn.stateUpdateHandler = { [weak self, weak peer] state in
            guard let self, let peer, peer.conn === conn else { return }
            switch state {
            case .ready:
                peer.isConnected = true
                self.startReceiving(conn: conn, peer: peer)
                self.sendHandshake(peer: peer)
            case .failed, .cancelled:
                self.dropPeer(peer)
            default: break
            }
        }
        conn.start(queue: nwQueue)
    }

    private func dropPeer(_ peer: Peer) {
        let wasConnected = peer.isConnected
        peer.isConnected = false
        let conn = peer.conn
        peer.conn = nil
        conn?.cancel()
        var removed = false
        if peers[peer.id] === peer { peers.removeValue(forKey: peer.id); removed = true }
        if wasConnected { emit(.peerLeft(peer.name)) }
        if removed || wasConnected { emit(.peersChanged(snapshot())) }
    }

    private func snapshot() -> [RSPeerInfo] {
        peers.values.filter(\.isConnected)
            .map { RSPeerInfo(id: $0.id, name: $0.name, ip: $0.ip) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func emit(_ event: RSChatEvent) {
        let cb = onEvent
        DispatchQueue.main.async { cb?(event) }
    }

    // MARK: Receive / framing

    private func startReceiving(conn: NWConnection, peer: Peer) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 262_144) {
            [weak self, weak peer] data, _, isComplete, error in
            guard let self, let peer, peer.conn === conn else { return }
            if let data, !data.isEmpty {
                peer.recvBuf.append(data)
                self.processFrames(peer: peer)
            }
            if error != nil || isComplete { self.dropPeer(peer); return }
            self.startReceiving(conn: conn, peer: peer)
        }
    }

    private func sendFrame(_ data: Data, peer: Peer) {
        guard let conn = peer.conn else { return }
        var len = UInt32(data.count).bigEndian
        var frame = Data(bytes: &len, count: 4)
        frame.append(data)
        conn.send(content: frame, completion: .idempotent)
    }

    private func processFrames(peer: Peer) {
        while peer.recvBuf.count >= 4 {
            let s = peer.recvBuf.startIndex
            let b = peer.recvBuf
            let len = Int(UInt32(b[s]) << 24 | UInt32(b[s + 1]) << 16 | UInt32(b[s + 2]) << 8 | UInt32(b[s + 3]))
            guard len <= maxFrame else { dropPeer(peer); return }
            guard peer.recvBuf.count >= 4 + len else { break }
            let payload = Data(peer.recvBuf[(s + 4)..<(s + 4 + len)])
            peer.recvBuf.removeSubrange(s..<(s + 4 + len))
            handlePayload(payload, from: peer)
        }
    }

    private func handlePayload(_ payload: Data, from peer: Peer) {
        if payload.count < 512, let str = String(data: payload, encoding: .utf8) {
            if str.hasPrefix("HELLO|") {
                let parts = str.split(separator: "|", maxSplits: 2).map(String.init)
                guard parts.count == 3 else { return }
                let rid = parts[1], rname = parts[2]
                peer.name = rname
                if peer.id != rid {
                    if peers[peer.id] === peer { peers.removeValue(forKey: peer.id) }
                    peer.id = rid
                    peers[rid] = peer
                }
                peer.isConnected = true
                if !peer.helloDone {
                    peer.helloDone = true
                    emit(.peerJoined(rname))
                }
                emit(.peersChanged(snapshot()))
                return
            }
            if str.hasPrefix("TYPING|") {
                let parts = str.split(separator: "|", maxSplits: 3).map(String.init)
                guard parts.count == 4 else { return }
                emit(.typing(parts[2], parts[3] == "1"))
                return
            }
        }

        guard var msg = try? JSONDecoder().decode(RSMsg.self, from: payload) else { return }

        // Large-file handling: write the blob to disk immediately and free the Data.
        if msg.kind == .file || msg.kind == .image {
            if let blob = msg.fileData {
                let dest = RSChatFileBridge.messageFolder(id: msg.id)
                    .appendingPathComponent(RSChatFileBridge.safeName(msg.fileName ?? "file"))
                if (try? blob.write(to: dest, options: .atomic)) != nil {
                    msg.body = dest.path
                } else {
                    print("[RSChat] Could not write received file to disk")
                    msg.body = nil
                }
            } else {
                msg.body = nil     // never trust a path coming off the wire
            }
            msg.fileData = nil
        }
        emit(.received(msg))
    }

    private func sendHandshake(peer: Peer) {
        let str = "HELLO|\(localID)|\(displayName)"
        if let d = str.data(using: .utf8) { sendFrame(d, peer: peer) }
    }

    // MARK: UDP discovery

    private func startUDP() {
        udpQueue.async { [self] in
            let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd != -1 else { return }
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port   = udpPort.bigEndian
            addr.sin_addr   = in_addr(s_addr: INADDR_ANY)
            _ = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            udpSock = fd
            let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: udpQueue)
            src.setEventHandler { [weak self] in self?.udpReadable() }
            src.setCancelHandler { Darwin.close(fd) }
            src.resume()
            udpSrc = src

            let timer = DispatchSource.makeTimerSource(queue: udpQueue)
            timer.schedule(deadline: .now(), repeating: 2.0)
            timer.setEventHandler { [weak self] in self?.sendBeacon() }
            timer.resume()
            beaconTimer = timer
        }
    }

    private func sendBeacon() {
        guard udpSock != -1,
              let data = "RSCHAT|\(localID)|\(displayName)|\(tcpPort)".data(using: .utf8) else { return }
        // Subnet-directed broadcast first (255.255.255.255 is dropped by many routers).
        var destinations: [in_addr] = []
        if let bcast = subnetBroadcastAddr() { destinations.append(bcast) }
        destinations.append(in_addr(s_addr: 0xFFFFFFFF))

        for addr in destinations {
            var dest = sockaddr_in()
            dest.sin_family = sa_family_t(AF_INET)
            dest.sin_port   = udpPort.bigEndian
            dest.sin_addr   = addr
            data.withUnsafeBytes { ptr in
                _ = withUnsafePointer(to: &dest) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.sendto(udpSock, ptr.baseAddress!, data.count, 0, $0,
                                      socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }

    private func subnetBroadcastAddr() -> in_addr? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0 else { return nil }
        defer { freeifaddrs(ifaddr) }
        var ptr = ifaddr
        while let p = ptr {
            defer { ptr = p.pointee.ifa_next }
            let ifa = p.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  String(cString: ifa.ifa_name) == "en0",
                  let maskPtr = ifa.ifa_netmask else { continue }
            let ipNet = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let maskNet = maskPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let ipHost = UInt32(bigEndian: ipNet)
            let maskHost = UInt32(bigEndian: maskNet)
            return in_addr(s_addr: ((ipHost & maskHost) | ~maskHost).bigEndian)
        }
        return nil
    }

    private func udpReadable() {
        guard udpSock != -1 else { return }
        var buf = [UInt8](repeating: 0, count: 512)
        var sender = sockaddr_in()
        var slen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n = withUnsafeMutablePointer(to: &sender) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.recvfrom(udpSock, &buf, 512, 0, $0, &slen)
            }
        }
        guard n > 0 else { return }
        let parts = String(bytes: buf.prefix(n), encoding: .utf8)?.split(separator: "|").map(String.init) ?? []
        guard parts.count == 4, parts[0] == "RSCHAT" else { return }
        let pid = parts[1], pname = parts[2]
        guard pid != localID else { return }

        var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var inAddr = sender.sin_addr
        inet_ntop(AF_INET, &inAddr, &ipBuf, socklen_t(INET_ADDRSTRLEN))
        let ip = String(cString: ipBuf)

        // Only the device with the lower ID dials, so two phones never open
        // simultaneous connections to each other.
        nwQueue.async { [self] in
            guard peers[pid] == nil, !peers.values.contains(where: { $0.ip == ip }) else { return }
            guard localID < pid else { return }
            openConnection(to: ip, knownID: pid, knownName: pname)
        }
    }

    // MARK: Local IP

    func localIP() -> String? {
        var addr: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0 else { return nil }
        defer { freeifaddrs(ifaddr) }
        var ptr = ifaddr
        while let p = ptr {
            defer { ptr = p.pointee.ifa_next }
            let ifa = p.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  String(cString: ifa.ifa_name) == "en0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            addr = String(cString: host)
        }
        return addr
    }
}

// MARK: - Rows

struct RSChatRow: Identifiable {
    enum Content {
        case separator(String)
        case message(RSMsg, showHeader: Bool, isLast: Bool)
    }
    let id: String
    let content: Content
}

// MARK: - Model

@MainActor @Observable
final class RSChatModel {

    struct Toast: Identifiable, Equatable {
        enum Style { case success, error, info }
        let id = UUID()
        let text: String
        let style: Style
    }

    private(set) var msgs: [RSMsg] = []
    private(set) var rows: [RSChatRow] = []
    private(set) var peers: [RSPeerInfo] = []
    private(set) var typingName: String?
    private(set) var toast: Toast?
    private(set) var savedIPs: [String] = []
    private(set) var replyingTo: RSMsg?
    private(set) var lastWasOutbound = false
    /// Files handed over by the Library ("Send via RS Chat"), waiting for the user to hit Send.
    private(set) var staged: [URL] = []

    var connectedCount: Int { peers.count }
    var localID: String { engine.localID }

    @ObservationIgnored private let engine = RSChatEngine.shared
    @ObservationIgnored private var typingHideTask: Task<Void, Never>?
    @ObservationIgnored private var typingSendTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var lastTypingSent = false

    private static let historyKey = "RSChat.history"
    private static let savedIPsKey = "RSChat.savedIPs"
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEE, d MMM"; return f
    }()

    private var saveChatEnabled: Bool {
        UserDefaults.standard.object(forKey: "RSChat.saveEnabled") == nil
            ? true : UserDefaults.standard.bool(forKey: "RSChat.saveEnabled")
    }

    init() {
        if UserDefaults.standard.string(forKey: "RSChat.name") == nil {
            UserDefaults.standard.set(UIDevice.current.name, forKey: "RSChat.name")
        }
        savedIPs = UserDefaults.standard.stringArray(forKey: Self.savedIPsKey) ?? []
        loadHistory()
    }

    // MARK: Lifecycle

    func start() {
        engine.onEvent = { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
        engine.start()
    }

    func stop() {
        engine.stop()
        engine.onEvent = nil
        typingHideTask?.cancel(); typingSendTask?.cancel()
        if lastTypingSent { lastTypingSent = false }
        typingName = nil
        peers = []
    }

    private func handle(_ event: RSChatEvent) {
        switch event {
        case .received(let m):
            typingName = nil
            push(m)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .peerJoined(let n): showToast("\(n) joined", .success)
        case .peerLeft(let n):   showToast("\(n) left", .error)
        case .peersChanged(let p): peers = p
        case .typing(let n, let on): on ? showTyping(n) : (typingName = nil)
        }
    }

    // MARK: Sending

    func sendText(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let msg = RSMsg(id: UUID().uuidString, senderID: localID, senderName: engine.displayName,
                        kind: .text, body: text, fileName: nil, fileSize: nil, fileData: nil,
                        ts: Date().timeIntervalSince1970,
                        replyToID: replyingTo?.id,
                        replyToBody: replyingTo.map(previewText(of:)),
                        replyToSender: replyingTo?.senderName)
        push(msg)
        engine.send(msg)
        replyingTo = nil
        typingSendTask?.cancel()
        if lastTypingSent { lastTypingSent = false; engine.sendTyping(false) }
    }

    func sendAttachment(data: Data, name: String, kind: RSMsgKind) {
        let id = UUID().uuidString
        let dest = RSChatFileBridge.messageFolder(id: id)
            .appendingPathComponent(RSChatFileBridge.safeName(name))
        do { try data.write(to: dest, options: .atomic) }
        catch { showToast("Couldn't prepare \(name)", .error); return }

        let local = RSMsg(id: id, senderID: localID, senderName: engine.displayName, kind: kind,
                          body: dest.path, fileName: name, fileSize: data.count, fileData: nil,
                          ts: Date().timeIntervalSince1970)
        push(local)
        var wire = local
        wire.body = nil
        wire.fileData = data
        engine.send(wire)
    }

    /// Reads a file (security-scoped or in-sandbox) and sends it.
    func sendFile(at url: URL) async {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        let data = await Task.detached { try? Data(contentsOf: url, options: .mappedIfSafe) }.value
        guard let data else { showToast("Couldn't read \(name)", .error); return }
        sendAttachment(data: data, name: name, kind: .file)
    }

    func sendPhoto(_ raw: Data) async {
        let jpeg = await Task.detached { UIImage(data: raw)?.jpegData(compressionQuality: 0.65) }.value
        guard let jpeg else { showToast("Couldn't read photo", .error); return }
        sendAttachment(data: jpeg, name: "img_\(Int(Date().timeIntervalSince1970)).jpg", kind: .image)
    }

    // MARK: Staged files (from the Library)

    func stage(_ urls: [URL]) {
        var skippedFolder = false
        for u in urls {
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir { skippedFolder = true; continue }
            if !staged.contains(u) { staged.append(u) }
        }
        if skippedFolder { showToast("Folders can't be sent — zip them first", .info) }
    }

    func clearStaged() { staged = [] }

    func sendStaged() async {
        let list = staged
        staged = []
        for u in list { await sendFile(at: u) }
        if !list.isEmpty { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }

    // MARK: Typing

    func draftChanged(_ text: String) {
        let has = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if has != lastTypingSent { lastTypingSent = has; engine.sendTyping(has) }
        typingSendTask?.cancel()
        guard has else { return }
        typingSendTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            self.lastTypingSent = false
            self.engine.sendTyping(false)
        }
    }

    private func showTyping(_ name: String) {
        typingName = name
        typingHideTask?.cancel()
        typingHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            self?.typingName = nil
        }
    }

    // MARK: Reply

    func startReply(_ m: RSMsg) { replyingTo = m }
    func cancelReply() { replyingTo = nil }

    func previewText(of m: RSMsg) -> String {
        switch m.kind {
        case .file, .image: return m.fileName ?? "attachment"
        default:            return m.body ?? ""
        }
    }

    // MARK: Connections

    func connect(ip: String) {
        if !engine.isRunning { engine.start() }
        engine.connectManually(ip: ip)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    func disconnect(ip: String) {
        engine.disconnect(ip: ip)
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }

    func addSavedIP(_ ip: String) {
        var list = savedIPs.filter { $0 != ip }
        list.insert(ip, at: 0)
        savedIPs = Array(list.prefix(10))
        UserDefaults.standard.set(savedIPs, forKey: Self.savedIPsKey)
    }

    func removeSavedIP(_ ip: String) {
        savedIPs.removeAll { $0 == ip }
        UserDefaults.standard.set(savedIPs, forKey: Self.savedIPsKey)
    }

    // MARK: Library

    func saveToLibrary(_ m: RSMsg, into folder: URL? = nil) {
        guard let path = m.body, let name = m.fileName,
              FileManager.default.fileExists(atPath: path) else {
            showToast("File unavailable", .error); return
        }
        do {
            _ = try RSChatFileBridge.copyFile(at: URL(fileURLWithPath: path), as: name,
                                              into: folder ?? RSChatFileBridge.userSaveFolder)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            showToast("Saved to Library", .success)
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            showToast("Save failed: \(error.localizedDescription)", .error)
        }
    }

    // MARK: History

    func clearHistory() {
        for m in msgs where m.kind == .file || m.kind == .image {
            RSChatFileBridge.removeMessageFolder(id: m.id)
        }
        msgs = []
        rows = []
        UserDefaults.standard.removeObject(forKey: Self.historyKey)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func loadHistory() {
        guard saveChatEnabled,
              let data = UserDefaults.standard.data(forKey: Self.historyKey),
              let saved = try? JSONDecoder().decode([RSMsg].self, from: data) else { return }
        msgs = saved
        rebuildRows()
    }

    private func saveHistory() {
        guard saveChatEnabled else { return }
        let trimmed = Array(msgs.suffix(500))
        if let data = try? JSONEncoder().encode(trimmed) {
            UserDefaults.standard.set(data, forKey: Self.historyKey)
        }
    }

    private func push(_ msg: RSMsg) {
        msgs.append(msg)
        lastWasOutbound = msg.senderID == localID
        saveHistory()
        rebuildRows()
    }

    private func rebuildRows() {
        let visible = msgs.filter { $0.kind != .typing }
        var out: [RSChatRow] = []
        var lastDay: String?
        for (i, m) in visible.enumerated() {
            let day = Self.dayLabel(m.date)
            if day != lastDay {
                out.append(RSChatRow(id: "sep-\(m.id)", content: .separator(day)))
                lastDay = day
            }
            let prev = i > 0 ? visible[i - 1] : nil
            let next = i + 1 < visible.count ? visible[i + 1] : nil
            let showHeader = prev == nil || prev?.senderID != m.senderID
                || Self.dayLabel(prev!.date) != day
            let isLast = next == nil || next?.senderID != m.senderID
            out.append(RSChatRow(id: m.id, content: .message(m, showHeader: showHeader, isLast: isLast)))
        }
        rows = out
    }

    private static func dayLabel(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        return dayFormatter.string(from: date)
    }

    // MARK: Toast

    func showToast(_ text: String, _ style: Toast.Style) {
        toast = Toast(text: text, style: style)
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }
}

// MARK: - Small helpers

private let rsAvatarKeyPaths: [KeyPath<MenuAccentPalette, MenuAccentColors>] =
    [\.purple, \.teal, \.blue, \.coral, \.pink, \.amber]

/// Stable per-name colour (String.hashValue is randomised per launch).
private func rsAvatarColors(for name: String, tokens: MenuTokenProviding) -> MenuAccentColors {
    let sum = name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
    return tokens.colors.accents[keyPath: rsAvatarKeyPaths[sum % rsAvatarKeyPaths.count]]
}

private func rsInitial(_ s: String) -> String {
    String(s.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased()
}

private func rsLinkified(_ s: String, linkColor: Color) -> AttributedString {
    var out = AttributedString(s)
    guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return out }
    let full = NSRange(location: 0, length: (s as NSString).length)
    for m in detector.matches(in: s, range: full) {
        guard let url = m.url, let r = Range(m.range, in: s),
              let ar = Range(r, in: out) else { continue }
        out[ar].link = url
        out[ar].foregroundColor = linkColor
        out[ar].underlineStyle = .single
    }
    return out
}

private enum RSFileKind {
    case image, video, pdf, text, audio, archive, other

    init(fileName: String?) {
        let ext = ((fileName ?? "") as NSString).pathExtension.lowercased()
        switch ext {
        case "jpg", "jpeg", "png", "gif", "heic", "webp":      self = .image
        case "mp4", "mov", "m4v", "avi", "mkv":                self = .video
        case "pdf":                                            self = .pdf
        case "mp3", "m4a", "wav", "aac", "flac":               self = .audio
        case "zip", "rar", "7z", "tar", "gz":                  self = .archive
        case "txt", "md", "log", "swift", "py", "js", "ts", "html", "css", "json", "xml", "sh",
             "rb", "kt", "java", "csv", "yaml", "yml", "toml", "ini", "cfg", "h", "m", "c", "cpp", "gpc":
            self = .text
        default:                                               self = .other
        }
    }

    var icon: String {
        switch self {
        case .image:   return "photo.fill"
        case .video:   return "film.fill"
        case .pdf:     return "doc.richtext.fill"
        case .text:    return "doc.text.fill"
        case .audio:   return "music.note"
        case .archive: return "archivebox.fill"
        case .other:   return "doc.fill"
        }
    }

    var hasPreview: Bool { self == .image || self == .video || self == .pdf }
}

private enum RSThumbs {
    private static let cache = NSCache<NSString, UIImage>()

    static func make(path: String, scale: CGFloat) async -> UIImage? {
        if let hit = cache.object(forKey: path as NSString) { return hit }
        let request = QLThumbnailGenerator.Request(
            fileAt: URL(fileURLWithPath: path),
            size: CGSize(width: 320, height: 200),
            scale: scale,
            representationTypes: .all)
        guard let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }
        let image = rep.uiImage
        cache.setObject(image, forKey: path as NSString)
        return image
    }
}

// MARK: - Launcher (Menu route)

/// Pushed by MenuView; immediately presents RS Chat full-screen (its own keyboard
/// handling, no floating tab bar over the input) and pops itself when closed.
struct RSChatLauncher: View {
    @Environment(\.dismiss) private var dismiss
    @State private var presented = false
    @State private var didPresent = false

    var body: some View {
        Color.clear
            .menuScreenBackground(image: nil)
            .onAppear {
                guard !didPresent else { return }
                didPresent = true
                presented = true
            }
            .fullScreenCover(isPresented: $presented, onDismiss: { dismiss() }) {
                RSChatView(onClose: { presented = false })
            }
    }
}

// MARK: - Chat screen

struct RSChatView: View {
    var onClose: () -> Void
    /// Files to stage in the composer on open (Library → "Send via RS Chat").
    var stagedFiles: [URL] = []

    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @ObservedObject private var settingsStore = AppSettingsStore.shared

    @State private var model = RSChatModel()
    @State private var draft = ""
    @FocusState private var inputFocused: Bool

    @AppStorage("RSChat.saveEnabled") private var saveChat = true
    @AppStorage("RSChat.wallpaper") private var wallpaper = "menu"
    @State private var customWallpaper: UIImage?
    @State private var wallpaperRev = 0

    @State private var isNearBottom = true
    @State private var sendCount = 0

    @State private var showPeers = false
    @State private var showWallpaper = false
    @State private var showTXT = false
    @State private var showLibraryPicker = false
    @State private var showFileImporter = false
    @State private var showPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showClearConfirm = false
    @State private var quickLookURL: URL?
    @State private var textDoc: RSTextDoc?
    @State private var saveTarget: RSMsg?
    @State private var showSaveDialog = false
    @State private var folderPick: RSFolderPick?

    private var accent: Color { accentManager.current.accent }
    private var gradientColors: [Color] {
        let g = accentManager.current.gradient
        return g.isEmpty ? [accent, accent] : g
    }
    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // MARK: Body (split so each chain type-checks quickly)

    private var base: some View {
        VStack(spacing: 0) {
            header
            messageArea
        }
        .background { wallpaperBackground }
        .safeAreaInset(edge: .bottom, spacing: 0) { inputBar }
        .tint(accent)
        .preferredColorScheme(.dark)
        .task(id: "\(wallpaper)-\(wallpaperRev)") {
            customWallpaper = wallpaper == "image" ? RSWallpaperStore.load() : nil
        }
        .onChange(of: draft) { _, new in model.draftChanged(new) }
        .sensoryFeedback(.success, trigger: sendCount)
    }

    private var withSheets: some View {
        base
            .sheet(isPresented: $showPeers) { RSPeersSheet(model: model) }
            .sheet(isPresented: $showWallpaper) {
                RSWallpaperSheet(selection: $wallpaper,
                                 hasMenuImage: settingsStore.backgroundImage != nil,
                                 onCustomChanged: { wallpaperRev += 1 })
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showTXT) {
                RSTXTComposerView { _, name, data in
                    model.sendAttachment(data: data, name: name, kind: .file)
                }
            }
            .sheet(isPresented: $showLibraryPicker) {
                RSChatLibraryPicker { url in Task { await model.sendFile(at: url) } }
            }
            .sheet(item: $textDoc) { RSTextViewer(doc: $0) }
            .sheet(item: $folderPick) { pick in
                LibraryMovePicker(items: [pick.url], startAt: LibraryStore.documents, mode: .copy) { _, dest in
                    model.saveToLibrary(pick.message, into: dest)
                }
                .presentationDetents([.large])
            }
    }

    var body: some View {
        withSheets
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item],
                          allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                Task { for u in urls { await model.sendFile(at: u) } }
            }
            .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems,
                          maxSelectionCount: 10, matching: .images)
            .onChange(of: photoItems) { _, items in
                guard !items.isEmpty else { return }
                let picked = items
                photoItems = []
                Task {
                    for item in picked {
                        if let d = try? await item.loadTransferable(type: Data.self) {
                            await model.sendPhoto(d)
                        }
                    }
                }
            }
            .quickLookPreview($quickLookURL)
            .confirmationDialog("Clear Chat History?", isPresented: $showClearConfirm,
                                titleVisibility: .visible) {
                Button("Clear History", role: .destructive) { model.clearHistory() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Removes all messages and the transferred copies. Files you saved to the Library are kept.")
            }
            .confirmationDialog("Save to Library", isPresented: $showSaveDialog,
                                titleVisibility: .visible, presenting: saveTarget) { m in
                Button("Save to “RS Chat” folder") { model.saveToLibrary(m) }
                Button("Choose Folder…") { folderPick = RSFolderPick(message: m) }
                Button("Cancel", role: .cancel) {}
            } message: { m in
                Text(m.fileName ?? "")
            }
            .onAppear {
                model.start()
                if !stagedFiles.isEmpty { model.stage(stagedFiles) }
            }
            .onDisappear { model.stop() }
    }

    // MARK: Wallpaper

    @ViewBuilder
    private var wallpaperBackground: some View {
        if wallpaper == "image", let customWallpaper {
            Color.clear
                .overlay {
                    Image(uiImage: customWallpaper).resizable().scaledToFill().allowsHitTesting(false)
                }
                .overlay(Color.black.opacity(0.4))
                .clipped()
                .ignoresSafeArea()
        } else if wallpaper.hasPrefix("gradient:"),
                  let idx = Int(wallpaper.dropFirst("gradient:".count)),
                  idx < RSWallpaperPreset.all.count {
            LinearGradient(colors: RSWallpaperPreset.all[idx].colors,
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
        } else {
            AppHeaderTheme.backgroundView(image: wallpaper == "menu" ? settingsStore.backgroundImage : nil)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            headerButton("xmark") {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onClose()
            }

            VStack(alignment: .leading, spacing: 1) {
                Text("LOCAL NETWORK")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(2)
                    .foregroundStyle(LinearGradient(colors: gradientColors,
                                                    startPoint: .leading, endPoint: .trailing))
                Text("RS Chat")
                    .font(.system(size: 24, weight: .heavy, design: .rounded))
                    .foregroundColor(tokens.colors.textPrimary)
            }

            Spacer(minLength: 6)

            statusPill

            headerButton("person.2") { showPeers = true }

            Menu {
                Toggle(isOn: $saveChat) { Label("Save Chat History", systemImage: "externaldrive") }
                Button { showWallpaper = true } label: { Label("Wallpaper", systemImage: "photo.artframe") }
                Button { showPeers = true } label: { Label("Peers & Connect", systemImage: "network") }
                Divider()
                Button(role: .destructive) { showClearConfirm = true } label: {
                    Label("Clear Chat History", systemImage: "trash")
                }
            } label: {
                headerIcon("ellipsis")
            }
        }
        .padding(.horizontal, tokens.spacing.horizontalPadding)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) { Rectangle().fill(tokens.colors.divider).frame(height: 0.5) }
    }

    private var statusPill: some View {
        let n = model.connectedCount
        let connected = n > 0
        let teal = tokens.colors.accents.teal
        return HStack(spacing: 5) {
            Image(systemName: "circle.fill")
                .font(.system(size: 7))
                .symbolEffect(.pulse, isActive: !connected)
            Text(connected ? "\(n)" : "Scanning")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
        }
        .foregroundColor(connected ? teal.foreground : tokens.colors.textSecondary)
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(Capsule().fill(connected ? teal.background : tokens.colors.groupBackground))
        .animation(.easeOut(duration: 0.2), value: connected)
    }

    private func headerIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(tokens.colors.textSecondary)
            .frame(width: 36, height: 36)
            .background(Circle().fill(tokens.colors.groupBackground))
            .overlay(Circle().strokeBorder(tokens.colors.divider, lineWidth: 0.5))
    }

    private func headerButton(_ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { headerIcon(name) }
            .buttonStyle(.plain)
    }

    // MARK: Messages

    private var messageArea: some View {
        ZStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.rows) { row in
                            rowView(row)
                                .id(row.id)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.vertical, 8)
                    .animation(.spring(response: 0.4, dampingFraction: 0.82), value: model.rows.count)
                }
                .scrollIndicators(.hidden)
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .onScrollGeometryChange(for: Bool.self) { g in
                    g.contentOffset.y + g.containerSize.height >= g.contentSize.height - 80
                } action: { _, near in
                    isNearBottom = near
                }
                .onChange(of: model.rows.last?.id) { _, _ in
                    if isNearBottom || model.lastWasOutbound {
                        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                }
                .onChange(of: inputFocused) { _, focused in
                    if focused {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                        }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo("bottom", anchor: .bottom) }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(tokens.colors.textPrimary)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(.ultraThinMaterial))
                            .overlay(Circle().strokeBorder(tokens.colors.divider, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .padding(14)
                    .opacity(isNearBottom ? 0 : 1)
                    .scaleEffect(isNearBottom ? 0.8 : 1)
                    .allowsHitTesting(!isNearBottom)
                    .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isNearBottom)
                }
            }

            if model.rows.isEmpty { emptyState }
        }
        .overlay(alignment: .top) {
            if let t = model.toast {
                RSToastPill(toast: t)
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: model.toast)
    }

    @ViewBuilder
    private func rowView(_ row: RSChatRow) -> some View {
        switch row.content {
        case .separator(let text):
            RSDateSeparator(text: text)

        case .message(let m, let showHeader, let isLast):
            let own = m.senderID == model.localID
            switch m.kind {
            case .system, .typing:
                RSSystemPill(text: m.body ?? "")
            case .text:
                RSBubbleRow(msg: m, own: own, showHeader: showHeader, isLast: isLast, accent: accent) {
                    model.startReply(m)
                    inputFocused = true
                }
                .transition(.scale(scale: 0.92, anchor: own ? .bottomTrailing : .bottomLeading)
                    .combined(with: .opacity))
            case .file, .image:
                RSFileRow(msg: m, own: own, showHeader: showHeader, accent: accent,
                          onView: { open(m) },
                          onSave: { saveTarget = m; showSaveDialog = true })
                .transition(.scale(scale: 0.92, anchor: own ? .bottomTrailing : .bottomLeading)
                    .combined(with: .opacity))
            }
        }
    }

    private var emptyState: some View {
        let blue = tokens.colors.accents.blue
        return VStack(spacing: 14) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 30, weight: .medium))
                .foregroundColor(blue.foreground)
                .frame(width: 72, height: 72)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(blue.background))
                .symbolEffect(.pulse)

            Text("No messages yet")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundColor(tokens.colors.textPrimary)

            Text("Send a message, or wait for a nearby device running RS Chat on the same Wi-Fi.")
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
                .multilineTextAlignment(.center)

            Button { showPeers = true } label: {
                Label("Connect by IP", systemImage: "network")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 22).padding(.vertical, 12)
                    .background(Capsule().fill(accent))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 40)
        .offset(y: -30)
    }

    // MARK: Input

    private var inputBar: some View {
        VStack(spacing: 0) {
            if !model.staged.isEmpty { stagedBar }
            if let r = model.replyingTo { replyBar(r) }
            if let name = model.typingName { typingBar(name) }

            HStack(alignment: .bottom, spacing: 10) {
                attachMenu

                TextField("", text: $draft,
                          prompt: Text("Message…").foregroundColor(tokens.colors.textSecondary),
                          axis: .vertical)
                    .lineLimit(1...5)
                    .focused($inputFocused)
                    .font(.system(size: 16))
                    .foregroundColor(tokens.colors.textPrimary)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(tokens.colors.groupBackground))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(inputFocused ? accent.opacity(0.7) : tokens.colors.divider,
                                      lineWidth: inputFocused ? 1 : 0.5))

                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 34))
                        .foregroundColor(canSend ? accent : tokens.colors.textSecondary.opacity(0.5))
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .animation(.easeOut(duration: 0.15), value: canSend)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Rectangle().fill(tokens.colors.divider).frame(height: 0.5) }
        .animation(.snappy(duration: 0.25), value: model.staged.count)
        .animation(.snappy(duration: 0.25), value: model.replyingTo?.id)
        .animation(.snappy(duration: 0.25), value: model.typingName)
    }

    private var attachMenu: some View {
        Menu {
            Button { showPhotoPicker = true } label: { Label("Photo", systemImage: "photo") }
            Button { showFileImporter = true } label: { Label("File", systemImage: "doc") }
            Button { showLibraryPicker = true } label: { Label("From Library", systemImage: "folder") }
            Button { showTXT = true } label: { Label("Generate TXT", systemImage: "text.badge.plus") }
        } label: {
            Image(systemName: "plus.circle.fill")
                .font(.system(size: 30))
                .foregroundColor(accent)
                .frame(width: 38, height: 38)
        }
    }

    private var stagedBar: some View {
        let n = model.staged.count
        let title = n == 1 ? model.staged[0].lastPathComponent : "\(n) files ready to send"
        return HStack(spacing: 10) {
            Image(systemName: "paperclip")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(accent)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(accent.opacity(0.15)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(1)
                Text(model.connectedCount > 0 ? "Sending to \(model.connectedCount) peer\(model.connectedCount == 1 ? "" : "s")"
                                              : "No peers connected yet")
                    .font(.system(size: 11))
                    .foregroundColor(model.connectedCount > 0 ? tokens.colors.accents.teal.foreground
                                                               : tokens.colors.textSecondary)
            }
            Spacer(minLength: 0)
            Button { Task { await model.sendStaged(); sendCount += 1 } } label: {
                Text("Send")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16).padding(.vertical, 7)
                    .background(Capsule().fill(accent))
            }
            .buttonStyle(.plain)
            Button { model.clearStaged() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundColor(tokens.colors.textSecondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func replyBar(_ m: RSMsg) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5).fill(accent).frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text("Replying to \(m.senderID == model.localID ? "yourself" : m.senderName)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(accent)
                Text(model.previewText(of: m))
                    .font(.system(size: 12))
                    .foregroundColor(tokens.colors.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { model.cancelReply() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundColor(tokens.colors.textSecondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(height: 52)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func typingBar(_ name: String) -> some View {
        HStack(spacing: 8) {
            RSTypingDots(color: accent)
            Text("\(name) is typing…")
                .font(.system(size: 12))
                .foregroundColor(tokens.colors.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func send() {
        guard canSend else { return }
        model.sendText(draft)
        draft = ""
        sendCount += 1
    }

    // MARK: Opening files

    private func open(_ m: RSMsg) {
        guard let path = m.body, FileManager.default.fileExists(atPath: path) else {
            model.showToast("File unavailable", .error); return
        }
        let url = URL(fileURLWithPath: path)
        if RSFileKind(fileName: m.fileName) == .text,
           let text = RSTextViewer.read(url) {
            textDoc = RSTextDoc(fileName: m.fileName ?? "file", text: text, url: url)
        } else {
            quickLookURL = url
        }
    }
}

// MARK: - Identifiable helpers

struct RSFolderPick: Identifiable {
    let id = UUID()
    let message: RSMsg
    var url: URL { URL(fileURLWithPath: message.body ?? "") }
}

struct RSTextDoc: Identifiable {
    let id = UUID()
    let fileName: String
    let text: String
    let url: URL
}

// MARK: - Rows

private struct RSDateSeparator: View {
    @Environment(\.menuTokens) private var tokens
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            line
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(tokens.colors.textSecondary)
            line
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var line: some View {
        Rectangle().fill(tokens.colors.divider).frame(height: 0.5)
    }
}

private struct RSSystemPill: View {
    @Environment(\.menuTokens) private var tokens
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(tokens.colors.textSecondary)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(Capsule().fill(tokens.colors.groupBackground))
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
    }
}

private struct RSBubbleRow: View {
    @Environment(\.menuTokens) private var tokens
    let msg: RSMsg
    let own: Bool
    let showHeader: Bool
    let isLast: Bool
    let accent: Color
    let onReply: () -> Void

    @State private var dragX: CGFloat = 0
    @State private var armed = false

    private var avatar: MenuAccentColors { rsAvatarColors(for: msg.senderName, tokens: tokens) }
    private var linkColor: Color { own ? .white.opacity(0.95) : Color(red: 0.49, green: 0.78, blue: 1.0) }

    var body: some View {
        ZStack(alignment: own ? .trailing : .leading) {
            Image(systemName: "arrowshape.turn.up.left.fill")
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(accent)
                .padding(.horizontal, 22)
                .opacity(Double(min(abs(dragX) / 40, CGFloat(1))))

            row.offset(x: dragX)
        }
        .simultaneousGesture(swipeToReply)
        .contextMenu {
            Button { onReply() } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
            Button {
                UIPasteboard.general.string = msg.body
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } label: { Label("Copy", systemImage: "doc.on.doc") }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: armed) { _, new in new }
    }

    private var row: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if own {
                Spacer(minLength: 52)
            } else {
                avatarView
            }

            VStack(alignment: own ? .trailing : .leading, spacing: 3) {
                if showHeader && !own {
                    Text(msg.senderName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(avatar.foreground)
                        .padding(.leading, 6)
                }
                bubble
                if isLast {
                    Text(msg.date.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(tokens.colors.textSecondary)
                        .padding(.horizontal, 6)
                }
            }

            if !own { Spacer(minLength: 52) }
        }
        .padding(.horizontal, 12)
        .padding(.top, showHeader ? 6 : 1.5)
        .padding(.bottom, isLast ? 4 : 0)
    }

    @ViewBuilder
    private var avatarView: some View {
        if isLast {
            Text(rsInitial(msg.senderName))
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundColor(avatar.foreground)
                .frame(width: 30, height: 30)
                .background(Circle().fill(avatar.background))
        } else {
            Color.clear.frame(width: 30, height: 30)
        }
    }

    private var bubble: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let quote = msg.replyToBody, !quote.isEmpty { quoteBlock(quote) }
            Text(rsLinkified(msg.body ?? "", linkColor: linkColor))
                .font(.system(size: 15))
                .foregroundColor(own ? .white : tokens.colors.textPrimary)
        }
        .padding(.horizontal, 13).padding(.vertical, 9)
        .background(bubbleShape.fill(own ? accent : tokens.colors.accents.neutral.background))
        .overlay(bubbleShape.strokeBorder(own ? Color.clear : tokens.colors.divider, lineWidth: 0.5))
    }

    private var bubbleShape: UnevenRoundedRectangle {
        let big: CGFloat = 20, small: CGFloat = 6
        return UnevenRoundedRectangle(
            topLeadingRadius: big,
            bottomLeadingRadius: (!own && isLast) ? small : big,
            bottomTrailingRadius: (own && isLast) ? small : big,
            topTrailingRadius: big,
            style: .continuous)
    }

    private func quoteBlock(_ text: String) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(own ? Color.white.opacity(0.5) : accent)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(msg.replyToSender ?? "Unknown")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(own ? .white.opacity(0.9) : accent)
                Text(text)
                    .font(.system(size: 11))
                    .foregroundColor(own ? .white.opacity(0.65) : tokens.colors.textSecondary)
                    .lineLimit(1)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.08)))
        .fixedSize(horizontal: false, vertical: true)
    }

    // Swipe left (own) / right (incoming) to reply.
    private var swipeToReply: some Gesture {
        DragGesture(minimumDistance: 20)
            .onChanged { v in
                guard abs(v.translation.width) > abs(v.translation.height) * 1.5 else { return }
                let dir: CGFloat = own ? -1 : 1
                let t = v.translation.width * dir
                guard t > 0 else { dragX = 0; return }
                dragX = min(t, 90) * 0.6 * dir
                armed = t >= 70
            }
            .onEnded { v in
                let dir: CGFloat = own ? -1 : 1
                let t = v.translation.width * dir
                let horizontal = abs(v.translation.width) > abs(v.translation.height) * 1.5
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { dragX = 0 }
                armed = false
                if horizontal && t >= 70 { onReply() }
            }
    }
}

private struct RSFileRow: View {
    @Environment(\.menuTokens) private var tokens
    @Environment(\.displayScale) private var displayScale
    let msg: RSMsg
    let own: Bool
    let showHeader: Bool
    let accent: Color
    let onView: () -> Void
    let onSave: () -> Void

    @State private var thumb: UIImage?

    private var avatar: MenuAccentColors { rsAvatarColors(for: msg.senderName, tokens: tokens) }

    var body: some View {
        let kind = RSFileKind(fileName: msg.fileName)
        let path = msg.body ?? ""
        let exists = !path.isEmpty && FileManager.default.fileExists(atPath: path)

        HStack(alignment: .bottom, spacing: 8) {
            if own { Spacer(minLength: 40) }

            VStack(alignment: own ? .trailing : .leading, spacing: 3) {
                if !own && showHeader {
                    Text(msg.senderName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(avatar.foreground)
                        .padding(.leading, 6)
                }
                card(kind: kind, path: path, exists: exists)
                Text(msg.date.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundColor(tokens.colors.textSecondary)
                    .padding(.horizontal, 6)
            }

            if !own { Spacer(minLength: 40) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    private func card(kind: RSFileKind, path: String, exists: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            if kind.hasPreview && exists { preview(kind: kind, path: path) }

            HStack(spacing: 10) {
                if !(kind.hasPreview && exists) {
                    Image(systemName: kind.icon)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(accent)
                        .frame(width: 42, height: 42)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(accent.opacity(0.15)))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(msg.fileName ?? "file")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(tokens.colors.textPrimary)
                        .lineLimit(2)
                    Text(exists ? ByteCountFormatter.string(fromByteCount: Int64(msg.fileSize ?? 0),
                                                            countStyle: .file)
                                : "No longer available")
                        .font(.system(size: 12))
                        .foregroundColor(tokens.colors.textSecondary)
                }
                Spacer(minLength: 0)
            }
            .padding(12)

            if exists {
                HStack(spacing: 8) {
                    Button(action: onView) { chipLabel("eye.fill", "View") }.buttonStyle(.plain)
                    Button(action: onSave) { chipLabel("folder.badge.plus", "Save") }.buttonStyle(.plain)
                    ShareLink(item: URL(fileURLWithPath: path)) { chipLabel("square.and.arrow.up", "Share") }
                        .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: 290, alignment: .leading)
        .background(shape.fill(own ? accent.opacity(0.22) : tokens.colors.accents.neutral.background))
        .overlay(shape.strokeBorder(own ? accent.opacity(0.45) : tokens.colors.divider, lineWidth: 0.5))
        .clipShape(shape)
    }

    private func preview(kind: RSFileKind, path: String) -> some View {
        Color.clear
            .frame(height: 160)
            .overlay {
                ZStack {
                    tokens.colors.groupBackground
                    if let thumb {
                        Image(uiImage: thumb).resizable().scaledToFill()
                    } else {
                        ProgressView().tint(tokens.colors.textSecondary)
                    }
                    if kind == .video {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 44))
                            .foregroundColor(.white.opacity(0.9))
                            .shadow(radius: 6)
                    }
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture(perform: onView)
            .task(id: path) { thumb = await RSThumbs.make(path: path, scale: displayScale) }
    }

    private func chipLabel(_ icon: String, _ title: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
            Text(title).font(.system(size: 12, weight: .semibold))
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Capsule().fill(accent.opacity(0.15)))
        .foregroundColor(accent)
    }
}

private struct RSTypingDots: View {
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
                    .phaseAnimator([0.0, -4.0]) { dot, y in
                        dot.offset(y: y)
                    } animation: { _ in
                        .easeInOut(duration: 0.45).delay(Double(i) * 0.15)
                    }
            }
        }
        .frame(height: 12)
    }
}

private struct RSToastPill: View {
    @Environment(\.menuTokens) private var tokens
    let toast: RSChatModel.Toast

    var body: some View {
        let colors: MenuAccentColors
        let icon: String
        switch toast.style {
        case .success: colors = tokens.colors.accents.teal;  icon = "checkmark.circle.fill"
        case .error:   colors = tokens.colors.accents.coral; icon = "xmark.circle.fill"
        case .info:    colors = tokens.colors.accents.blue;  icon = "info.circle.fill"
        }
        return HStack(spacing: 6) {
            Image(systemName: icon)
            Text(toast.text).lineLimit(2)
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundColor(colors.foreground)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Capsule().fill(colors.background))
        .overlay(Capsule().strokeBorder(colors.foreground.opacity(0.25), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

// MARK: - Text viewer

private struct RSTextViewer: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.menuTokens) private var tokens
    let doc: RSTextDoc

    @State private var copied = false

    static func read(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    private var stats: String {
        let lines = doc.text.components(separatedBy: .newlines).count
        let words = doc.text.split(whereSeparator: \.isWhitespace).count
        let size = ByteCountFormatter.string(fromByteCount: Int64(doc.text.utf8.count), countStyle: .file)
        return "\(lines) lines · \(words) words · \(size)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(doc.text)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(tokens.colors.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                Text(stats)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundColor(tokens.colors.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(.ultraThinMaterial)
            }
            .menuScreenBackground(image: nil)
            .navigationTitle(doc.fileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = doc.text
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                    } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                    ShareLink(item: doc.url)
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Wallpaper

enum RSWallpaperPreset {
    static let all: [(name: String, colors: [Color])] = [
        ("Midnight",     [Color(hex: 0x0F0C29), Color(hex: 0x302B63)]),
        ("Deep Ocean",   [Color(hex: 0x0F2027), Color(hex: 0x203A43)]),
        ("Space Navy",   [Color(hex: 0x1A1A2E), Color(hex: 0x16213E)]),
        ("Crimson",      [Color(hex: 0x200122), Color(hex: 0x6F0000)]),
        ("Pure Black",   [Color(hex: 0x0D0D0D), Color(hex: 0x1A1A1A)]),
        ("Forest",       [Color(hex: 0x1B4332), Color(hex: 0x081C15)]),
        ("Violet Abyss", [Color(hex: 0x240046), Color(hex: 0x3C096C)]),
        ("Cobalt",       [Color(hex: 0x03045E), Color(hex: 0x023E8A)]),
    ]
}

enum RSWallpaperStore {
    private static var url: URL {
        RSChatFileBridge.supportRoot.appendingPathComponent("wallpaper.jpg")
    }

    static func load() -> UIImage? {
        if let img = UIImage(contentsOfFile: url.path) { return img }
        // Migrate the old UserDefaults copy once.
        if let data = UserDefaults.standard.data(forKey: "RSChat.wallpaperImage"),
           let img = UIImage(data: data) {
            save(img)
            UserDefaults.standard.removeObject(forKey: "RSChat.wallpaperImage")
            return img
        }
        return nil
    }

    static func save(_ image: UIImage) {
        let maxSide: CGFloat = 1600
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let scaled = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        try? scaled.jpegData(compressionQuality: 0.85)?.write(to: url, options: .atomic)
    }

    static func remove() { try? FileManager.default.removeItem(at: url) }
}

private struct RSWallpaperSheet: View {
    @Binding var selection: String
    let hasMenuImage: Bool
    let onCustomChanged: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @State private var pickerItem: PhotosPickerItem?

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
    private var accent: Color { accentManager.current.accent }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Wallpaper").menuSectionHeaderStyle()
                        LazyVGrid(columns: columns, spacing: 12) {
                            swatch(id: "menu", title: hasMenuImage ? "Menu Background" : "Menu Theme") {
                                AppHeaderTheme.backgroundView(image: nil)
                            }
                            ForEach(Array(RSWallpaperPreset.all.enumerated()), id: \.offset) { i, p in
                                swatch(id: "gradient:\(i)", title: p.name) {
                                    LinearGradient(colors: p.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Custom").menuSectionHeaderStyle()
                        MenuGroupedSection {
                            PhotosPicker(selection: $pickerItem, matching: .images) {
                                SettingsRow(icon: "photo", title: "Choose Photo",
                                            subtitle: selection == "image" ? "Currently in use" : "Use your own image")
                            }
                            .buttonStyle(PressableRowStyle())

                            if selection == "image" {
                                MenuRowDivider()
                                Button {
                                    RSWallpaperStore.remove()
                                    selection = "menu"
                                    onCustomChanged()
                                } label: {
                                    SettingsRow(icon: "trash", title: "Remove Custom Photo", subtitle: "Back to Menu theme")
                                }
                                .buttonStyle(PressableRowStyle())
                            }
                        }
                    }
                }
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .menuScreenBackground(image: nil)
            .navigationTitle("Chat Wallpaper")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .onChange(of: pickerItem) { _, item in
                guard let item else { return }
                pickerItem = nil
                Task {
                    guard let data = try? await item.loadTransferable(type: Data.self),
                          let img = UIImage(data: data) else { return }
                    RSWallpaperStore.save(img)
                    selection = "image"
                    onCustomChanged()
                }
            }
        }
        .tint(accent)
        .preferredColorScheme(.dark)
    }

    private func swatch<Content: View>(id: String, title: String,
                                       @ViewBuilder content: () -> Content) -> some View {
        let selected = selection == id
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            selection = id
        } label: {
            ZStack(alignment: .bottomLeading) {
                content()
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(8)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.white)
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }
            .frame(height: 84)
            .clipShape(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
                .strokeBorder(selected ? accent : tokens.colors.divider, lineWidth: selected ? 2 : 0.5))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Attach from Library

private struct RSChatLibraryPicker: View {
    let onPick: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @State private var current = LibraryStore.documents
    @State private var entries: [LibraryEntry] = []

    private static func same(_ a: URL, _ b: URL) -> Bool {
        a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path
    }
    private var atRoot: Bool { Self.same(current, LibraryStore.documents) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    MenuGroupedSection {
                        if !atRoot {
                            Button { current = current.deletingLastPathComponent() } label: {
                                SettingsRow(icon: "arrow.turn.left.up", title: "Up one level", subtitle: "")
                            }
                            .buttonStyle(PressableRowStyle())
                            if !entries.isEmpty { MenuRowDivider() }
                        }
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            Button {
                                if entry.isDirectory {
                                    current = entry.url
                                } else {
                                    onPick(entry.url)
                                    dismiss()
                                }
                            } label: {
                                entryRow(entry)
                            }
                            .buttonStyle(PressableRowStyle())
                            if index < entries.count - 1 { MenuRowDivider() }
                        }
                    }

                    if entries.isEmpty {
                        Text("This folder is empty")
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 28)
                    }
                }
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .menuScreenBackground(image: nil)
            .navigationTitle(atRoot ? "Library" : current.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } } }
            .task(id: current) { entries = LibraryStore.entries(in: current) }
        }
        .tint(accentManager.current.accent)
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
    }

    private func entryRow(_ e: LibraryEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: e.icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(e.tint)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: tokens.radii.iconBadge, style: .continuous)
                    .fill(e.tileFill))
            VStack(alignment: .leading, spacing: 1) {
                Text(e.name)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(1)
                if !e.isDirectory {
                    Text(ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file))
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: e.isDirectory ? "chevron.right" : "paperplane")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tokens.colors.chevron)
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
        .contentShape(Rectangle())
    }
}

// MARK: - Peers & Connect

private struct RSPeersSheet: View {
    let model: RSChatModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var accentManager = AccentThemeManager.shared

    @State private var nameDraft = RSChatEngine.shared.displayName
    @State private var localIP = RSChatEngine.shared.localIP()
    @State private var showAddIP = false
    @State private var ipDraft = ""
    @State private var showScanner = false
    @State private var copied = false

    private var accent: Color { accentManager.current.accent }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                    deviceSection
                    connectedSection
                    savedSection
                }
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .menuScreenBackground(image: nil)
            .navigationTitle("Peers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Add IP") { ipDraft = model.savedIPs.first ?? ""; showAddIP = true }
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
            .alert("Add IP Address", isPresented: $showAddIP) {
                TextField("192.168.1.42", text: $ipDraft)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) {}
                Button("Save & Connect") {
                    let ip = ipDraft.trimmingCharacters(in: .whitespaces)
                    guard !ip.isEmpty else { return }
                    model.addSavedIP(ip)
                    model.connect(ip: ip)
                }
            } message: {
                Text("Enter the other device's IP address.")
            }
            .sheet(isPresented: $showScanner) {
                RSQRScannerSheet { ip in
                    model.addSavedIP(ip)
                    model.connect(ip: ip)
                }
            }
        }
        .tint(accent)
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: Sections

    private var deviceSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("This Device").menuSectionHeaderStyle()
            MenuGroupedSection {
                HStack(spacing: 12) {
                    Image(systemName: "person.fill")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(accent)
                        .frame(width: 32)
                    TextField("", text: $nameDraft,
                              prompt: Text("Your name").foregroundColor(tokens.colors.textSecondary))
                        .font(tokens.typography.title)
                        .foregroundColor(tokens.colors.textPrimary)
                        .submitLabel(.done)
                        .onChange(of: nameDraft) { _, new in
                            let n = new.trimmingCharacters(in: .whitespaces)
                            if !n.isEmpty { RSChatEngine.shared.displayName = n }
                        }
                }
                .padding(.vertical, tokens.spacing.rowVerticalPadding)
                .padding(.horizontal, tokens.spacing.rowHorizontalPadding)

                MenuRowDivider()

                Button {
                    guard let localIP else { return }
                    UIPasteboard.general.string = localIP
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.8)); copied = false }
                } label: {
                    SettingsRow(icon: copied ? "checkmark" : "wifi",
                                title: localIP ?? "No Wi-Fi",
                                subtitle: copied ? "Copied" : "Your local IP — tap to copy")
                }
                .buttonStyle(PressableRowStyle())

                if let localIP {
                    MenuRowDivider()
                    NavigationLink {
                        RSQRDisplayView(ip: localIP)
                    } label: {
                        SettingsRow(icon: "qrcode", title: "Show My QR Code",
                                    subtitle: "Let another device scan to connect")
                    }
                    .buttonStyle(PressableRowStyle())
                }

                MenuRowDivider()

                Button { showScanner = true } label: {
                    SettingsRow(icon: "qrcode.viewfinder", title: "Scan QR Code",
                                subtitle: "Connect to another device")
                }
                .buttonStyle(PressableRowStyle())
            }
        }
    }

    private var connectedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Connected (\(model.peers.count))").menuSectionHeaderStyle()
            MenuGroupedSection {
                if model.peers.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 15))
                            .foregroundColor(tokens.colors.textSecondary)
                            .frame(width: 32)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("No peers connected").font(tokens.typography.title)
                                .foregroundColor(tokens.colors.textPrimary)
                            Text("Waiting for discovery, or connect by IP / QR")
                                .font(tokens.typography.subtitle)
                                .foregroundColor(tokens.colors.textSecondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, tokens.spacing.rowVerticalPadding)
                    .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
                } else {
                    ForEach(Array(model.peers.enumerated()), id: \.element.id) { index, peer in
                        peerRow(peer)
                        if index < model.peers.count - 1 { MenuRowDivider() }
                    }
                }
            }
        }
    }

    private func peerRow(_ peer: RSPeerInfo) -> some View {
        let teal = tokens.colors.accents.teal
        return HStack(spacing: 12) {
            Text(rsInitial(peer.name))
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundColor(teal.foreground)
                .frame(width: 32, height: 32)
                .background(Circle().fill(teal.background))
            VStack(alignment: .leading, spacing: 1) {
                Text(peer.name).font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                Text(peer.ip).font(.system(size: 12, design: .monospaced))
                    .foregroundColor(tokens.colors.textSecondary)
            }
            Spacer(minLength: 0)
            Button { model.disconnect(ip: peer.ip) } label: {
                Text("Disconnect")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(tokens.colors.destructive)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Capsule().fill(tokens.colors.destructive.opacity(0.15)))
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
    }

    private var savedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Saved IPs").menuSectionHeaderStyle()
            MenuGroupedSection {
                if model.savedIPs.isEmpty {
                    Text("No saved IPs — tap Add IP to save a device")
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, tokens.spacing.rowVerticalPadding + 4)
                        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
                } else {
                    ForEach(Array(model.savedIPs.enumerated()), id: \.element) { index, ip in
                        savedRow(ip)
                        if index < model.savedIPs.count - 1 { MenuRowDivider() }
                    }
                }
            }
        }
    }

    private func savedRow(_ ip: String) -> some View {
        let connected = model.peers.contains { $0.ip == ip || $0.id == ip }
        return Menu {
            if connected {
                Button(role: .destructive) { model.disconnect(ip: ip) } label: {
                    Label("Disconnect", systemImage: "wifi.slash")
                }
            } else {
                Button { model.connect(ip: ip) } label: { Label("Connect", systemImage: "arrow.clockwise") }
            }
            Button { UIPasteboard.general.string = ip } label: { Label("Copy IP", systemImage: "doc.on.doc") }
            Button(role: .destructive) { model.removeSavedIP(ip) } label: { Label("Remove", systemImage: "trash") }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: connected ? "wifi" : "wifi.slash")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(connected ? tokens.colors.accents.teal.foreground : tokens.colors.textSecondary)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ip).font(.system(size: 14.5, weight: .medium, design: .monospaced))
                        .foregroundColor(tokens.colors.textPrimary)
                    Text(connected ? "Connected" : "Tap for options")
                        .font(tokens.typography.subtitle)
                        .foregroundColor(connected ? tokens.colors.accents.teal.foreground : tokens.colors.textSecondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(tokens.colors.chevron)
            }
            .padding(.vertical, tokens.spacing.rowVerticalPadding)
            .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
            .contentShape(Rectangle())
        }
    }
}

// MARK: - QR

private enum RSQR {
    static func image(for string: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let out = filter.outputImage else { return nil }
        let scaled = out.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    static func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".")
        return parts.count == 4 && parts.allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
    }
}

private struct RSQRDisplayView: View {
    @Environment(\.menuTokens) private var tokens
    let ip: String

    var body: some View {
        VStack(spacing: 18) {
            if let img = RSQR.image(for: ip) {
                Image(uiImage: img)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 220, height: 220)
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white))
            }
            Text("My QR Code")
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundColor(tokens.colors.textPrimary)
            Text(ip)
                .font(.system(size: 17, weight: .medium, design: .monospaced))
                .foregroundColor(tokens.colors.accent)
            Text("On the other device: Peers → Scan QR Code")
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .menuScreenBackground(image: nil)
        .navigationTitle("My QR Code")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct RSQRScannerSheet: View {
    let onScan: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.menuTokens) private var tokens

    var body: some View {
        NavigationStack {
            Group {
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    RSScannerRepresentable { ip in
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        onScan(ip)
                        dismiss()
                    }
                    .ignoresSafeArea(edges: .bottom)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 28))
                            .foregroundColor(tokens.colors.textSecondary)
                        Text("Camera scanning isn't available")
                            .font(tokens.typography.title)
                            .foregroundColor(tokens.colors.textPrimary)
                        Text("Allow camera access in Settings, or connect by IP.")
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .menuScreenBackground(image: nil)
                }
            }
            .navigationTitle("Scan QR Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}

private struct RSScannerRepresentable: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: true,
            isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        DispatchQueue.main.async { try? vc.startScanning() }
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) {
        vc.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onScan: onScan) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onScan: (String) -> Void
        private var done = false
        init(onScan: @escaping (String) -> Void) { self.onScan = onScan }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in addedItems {
                if case .barcode(let code) = item,
                   let value = code.payloadStringValue, RSQR.isIPv4(value) {
                    done = true
                    dataScanner.stopScanning()
                    onScan(value)
                    return
                }
            }
        }
    }
}
