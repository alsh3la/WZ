//
//  DropTransfer.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//
//  Same file in both apps (Grim iOS: DropTransfer.swift, Grim Finder: DropSession.swift),
//  and wire-compatible with the Windows "Drop" app (protocol v2). Keep the service type,
//  the wire format, the key schedule and the dial rule identical everywhere.
//
//  Local network only (same Wi-Fi, or Apple peer-to-peer Wi-Fi between iPhone and Mac):
//  nothing goes through the internet or any server.
//
//  - Encrypted: P-256 key agreement + AES-256-GCM on every record.
//  - Pairing: first connection shows a 6-digit code on both devices; "Always Allow" pins the
//    other device's identity key (not its name), so later connections are silent and can't be spoofed.
//  - Heartbeat: ping every 5 s, connection dropped after 20 s of silence.
//  - Receiver checks free space before accepting and verifies SHA-256 after receiving.
//  - Clipboard: a `clip` record carries text; the receiver puts it on its clipboard and replies `done`.
//
//  Info.plist (both apps):
//    NSLocalNetworkUsageDescription = "Send files between your devices."
//    NSBonjourServices = [ "_grimdrop._tcp" ]
//  macOS sandbox: Incoming + Outgoing Network Connections, User Selected File (read/write),
//  Downloads Folder (read/write).
//

import Foundation
import Network
import CryptoKit
import Security
import UserNotifications
#if os(iOS)
import UIKit
import AppIntents
import AVFoundation
import CallKit
#else
import AppKit
#endif

// MARK: - Models

struct DropPeer: Hashable, Identifiable, Sendable {
    let displayName: String
    var id: String { displayName }
}

struct DropTransfer: Identifiable {
    enum Direction { case sending, receiving }
    enum State: Equatable { case active, done, failed(String) }

    let id: UUID
    let name: String
    let peer: String
    let direction: Direction
    var fraction: Double = 0
    var state: State = .active
}

enum DropAnswer: Sendable { case decline, allowOnce, alwaysAllow }

enum DropPowerAction: String, CaseIterable, Sendable {
    case shutdown, restart, sleep, lock, cancel
    case speaker, speakerOff        // experimental: the PC plays this iPhone's audio (Bluetooth), Grim 2.3+ on the PC

    var title: String {
        switch self {
        case .shutdown: "Shut Down"
        case .restart: "Restart"
        case .sleep: "Sleep"
        case .lock: "Lock"
        case .cancel: "Cancel Shutdown"
        case .speaker: "Play iPhone Audio on PC"
        case .speakerOff: "Stop iPhone Audio on PC"
        }
    }

    var symbol: String {
        switch self {
        case .shutdown: "power"
        case .restart: "arrow.clockwise"
        case .sleep: "moon.fill"
        case .lock: "lock.fill"
        case .cancel: "xmark.circle"
        case .speaker: "hifispeaker.fill"
        case .speakerOff: "speaker.slash.fill"
        }
    }
}

/// PC status from Drop on Windows. Missing values are nil (no NVIDIA GPU, older Drop…).
/// This iPhone's status, sent to PCs that understand "status" (on connect, every minute, when the battery changes).
struct DropPhoneStatus: Codable, Equatable, Sendable {
    var model: String?          // "iPhone 15 Pro" (or the identifier, "iPhone16,1")
    var os: String?             // "iOS 26.2"
    var app: String?            // Grim version
    var battery: Double?        // 0…1, nil when unknown
    var charging: Bool?
    var lowPower: Bool?
    var thermal: String?        // nominal, fair, serious, critical
    var storageFree: Int64?     // bytes available for important use
    var storageTotal: Int64?
    var library: Int64?         // bytes in Grim's Library
    var uptime: Double?         // seconds since the iPhone started
    var call: String?           // "ringing" or "active" (only while Grim runs in the background), nil otherwise
}

struct DropPCStats: Codable, Equatable, Sendable {
    var cpu: Double?            // %
    var ram: Int64?             // bytes in use
    var ramTotal: Int64?
    var gpuName: String?
    var gpu: Double?            // %
    var gpuTemp: Double?        // °C
    var gpuPower: Double?       // W
    var fan: Double?            // %
    var vram: Int64?            // bytes in use
    var vramTotal: Int64?
    var uptime: Int64?          // seconds
}

/// A file or folder on the PC, from a `list` reply.
struct DropFSEntry: Codable, Hashable, Identifiable, Sendable {
    var n: String               // name
    var d: Bool?                // folder
    var s: Int64?               // size in bytes
    var m: Int64?               // modified, ms since 1970
    var p: String?              // full path (top level only)

    var id: String { p ?? n }
    var isFolder: Bool { d ?? false }
    var modified: Date? { m.map { Date(timeIntervalSince1970: Double($0) / 1000) } }
}

/// A file downloaded from the PC with `fetchFromPC`.
struct DropDownload: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let peer: String
}

/// A screenshot that arrived from a PC.
struct DropScreenshot: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let peer: String
    let date: Date
}

/// Local notifications for PC alerts and transfers that finish while Grim isn't in front.
/// Ids are UUIDs, so they also show while the app is open.
enum DropNotifier {
    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    @MainActor static var appIsInFront: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState == .active
        #else
        NSApp.isActive
        #endif
    }
}

/// What a PC sends after connecting, so Grim can wake it later.
struct DropWakeInfo: Codable, Hashable, Sendable {
    var name: String
    var macs: [String]
    var broadcast: String?

    private static let key = "drop.wakeInfo"

    static func load() -> [String: DropWakeInfo] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: DropWakeInfo].self, from: data)) ?? [:]
    }

    static func save(_ all: [String: DropWakeInfo]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: key)
    }
}

/// A pending pairing request. Show `code` and ask the user to check the other device shows the same.
struct DropInvite: Identifiable {
    let id = UUID()
    let peer: DropPeer
    /// "123 456", identical on both devices unless someone is intercepting the connection.
    let code: String
    fileprivate let reply: @MainActor (DropAnswer) -> Void
}

enum DropError: LocalizedError {
    case closed, badFrame, declined(String), notConnected, outdated(String), tampered, rejected(String), cancelled
    case timedOut, noPairedDevice, emptyClipboard, notConnectedTo(String), noWakeInfo(String), wakeFailed(String)

    var errorDescription: String? {
        switch self {
        case .closed: "Connection closed."
        case .badFrame: "Unexpected data from the other device."
        case .declined(let name): "\(name) declined."
        case .notConnected: "Not connected."
        case .outdated(let name): "\(name) runs an older Drop. Update it on both devices."
        case .tampered: "Couldn't verify data from the other device, so the connection was closed."
        case .rejected(let reason): reason
        case .cancelled: "Cancelled."
        case .timedOut: "The other device didn't answer in time."
        case .noPairedDevice: "No paired device found. Open Drop on your PC or Mac (same Wi-Fi) and pair once from Grim › Mac Drop."
        case .emptyClipboard: "The clipboard has no text."
        case .notConnectedTo(let name): "\(name) isn't connected. Open Drop on it, on the same Wi-Fi."
        case .noWakeInfo(let name): "Grim doesn't know \(name)'s network address yet. Connect to it once while it's on."
        case .wakeFailed(let reason): "Couldn't send the wake signal: \(reason)"
        }
    }
}

// MARK: - Wire protocol

enum DropWire {
    static let serviceType = "_grimdrop._tcp"
    static let version = 2
    /// What this device understands, sent in hello. A PC lists what it serves (power, stats, shot, boost, list, fetch…).
    /// Kinds this side understands. "list"/"fetch": a PC may browse this iPhone's Library (if allowed in Mac Drop).
    static let capabilities = ["clip", "info", "alert", "list", "fetch", "search", "countdowns"]
    static let chunk = 256 * 1024
    static let maxHeader = 64 * 1024
    static let maxRecord = chunk + 64 * 1024
    static let maxClipBytes = 200_000

    enum Kind: UInt8 {
        case hello = 1, accept = 2, decline = 3
        case offer = 4, data = 5, end = 6
        case ready = 7, reject = 8, done = 9, failed = 10
        case ping = 11
        case clip = 12              // {id, text, ts}  → done
        case power = 13             // {id, name: shutdown|restart|sleep|lock|cancel} → done / failed{reason}
        case info = 14              // PC → phone on connect: {name, macs, bcast} for Wake-on-LAN
        case stats = 15             // {id} → done{id, stats}
        case shot = 16              // {id} → done{id, name}, then the screenshot as a normal file
        case alert = 17             // PC → device: {name: title, text: body}. No reply.
        case boost = 18             // {id, name: boost|reopen} → done{id, text: result}
        case list = 19              // {id, name: folder path, "" = allowed places} → done{id, path, entries, text?}
        case fetch = 20             // {id, name: path} → done{id, name}, then the file (folders zipped)
        case status = 21            // phone → PC: {phone}. No reply. Only to PCs that list "status".
        case search = 22            // {id, name: query} → done{id, entries (with p)}: find files in Library by name
        case mic = 23               // phone → PC: {id, name: start|stop, rate} → done / failed{reason}. Only to PCs that list "mic".
        case audio = 24             // phone → PC: [24][48 kHz mono Int16 LE PCM, 20 ms]. No reply (DropMic.swift).
        case countdowns = 25        // {id, name: push, text: list} → done; to a PC also {id, name: pull, size: part} → done{text, size: parts}
        case remote = 26            // phone → PC: {id, name: state|on|off} → done{text: JSON} / failed{reason} (PCRemote.swift). Only to PCs that list "remote".

        /// The name used in hello `caps` for request kinds (nil for the transfer plumbing).
        var capability: String? {
            switch self {
            case .clip: "clip"
            case .power: "power"
            case .info: "info"
            case .stats: "stats"
            case .shot: "shot"
            case .alert: "alert"
            case .boost: "boost"
            case .list: "list"
            case .fetch: "fetch"
            case .status: "status"
            case .search: "search"
            case .mic: "mic"
            case .countdowns: "countdowns"
            case .remote: "remote"
            default: nil
            }
        }
    }

    struct Header: Codable, Sendable {
        var name: String?
        var size: Int64?
        var v: Int?
        var e: String?          // ephemeral public key, X9.63, base64
        var s: String?          // identity public key, X9.63, base64
        var id: String?
        var sha: String?        // SHA-256, lowercase hex
        var reason: String?
        var text: String?       // clipboard text
        var ts: Int64?          // when it was copied, ms since 1970
        var macs: [String]?     // info: PC network adapters, "AA:BB:CC:DD:EE:FF"
        var bcast: String?      // info: subnet broadcast address
        var stats: DropPCStats? // stats reply
        var path: String?       // list reply: the folder shown
        var entries: [DropFSEntry]? // list reply
        var caps: [String]?         // hello: message kinds the device understands
        var phone: DropPhoneStatus? // status
        var rate: Int?              // mic: sample rate of the audio records
    }

    /// Plaintext frame, used only for hello: [kind u8][length u32][JSON].
    static func frame(_ kind: Kind, _ header: Header = Header()) -> Data {
        let json = (try? JSONEncoder().encode(header)) ?? Data("{}".utf8)
        var data = Data([kind.rawValue])
        data.append(bigEndian(UInt32(json.count)))
        data.append(json)
        return data
    }

    /// Record plaintext: [kind u8][JSON]  or  [5][raw bytes].
    static func message(_ kind: Kind, _ header: Header = Header()) -> Data {
        var data = Data([kind.rawValue])
        data.append((try? JSONEncoder().encode(header)) ?? Data("{}".utf8))
        return data
    }

    static func bigEndian(_ n: UInt32) -> Data {
        Data([UInt8(n >> 24 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)])
    }

    static func uint32(_ bytes: some Collection<UInt8>) -> UInt32 {
        bytes.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    /// Byte-wise UTF-8 order, identical on every platform. The lower name dials.
    static func precedes(_ a: String, _ b: String) -> Bool {
        Array(a.utf8).lexicographicallyPrecedes(Array(b.utf8))
    }
}

/// Text that arrived from another device's clipboard.
struct DropClip: Equatable, Sendable {
    let text: String
    let from: String
    let date: Date
}

enum DropClipboard {
    @MainActor static func write(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    /// Cuts text to what fits in one record.
    static func fit(_ text: String) -> String {
        guard text.utf8.count > DropWire.maxClipBytes else { return text }
        var cut = text
        while cut.utf8.count > DropWire.maxClipBytes { cut = String(cut.prefix(cut.count * 9 / 10)) }
        return cut
    }
}

enum DropMessage {
    case control(DropWire.Kind, DropWire.Header)
    case data(Data)
}

// MARK: - Crypto
//
//  Each device has a long-lived P-256 identity key (Keychain). Per connection both sides send an
//  ephemeral key, then:
//    ee = SHA256(ECDH(e_i, e_r))   es = SHA256(ECDH(s_i, e_r))   se = SHA256(ECDH(e_i, s_r))
//    salt = SHA256("grimdrop2" ‖ E_i ‖ S_i ‖ E_r ‖ S_r)          (i = dialing side, r = answering side)
//    okm  = HKDF-SHA256(ee ‖ es ‖ se, salt, "grimdrop2 keys", 68)
//    key i→r = okm[0..<32], key r→i = okm[32..<64], code = UInt32(okm[64..<68]) % 1 000 000
//  Records are AES-256-GCM, nonce = 4 zero bytes ‖ counter u64 (one counter per direction).
//  Only the holder of a trusted identity key can derive the keys, so trust is bound to the key, not the name.

enum DropCrypto {
    static func dh(_ privateKey: P256.KeyAgreement.PrivateKey, _ publicKey: P256.KeyAgreement.PublicKey) throws -> Data {
        let secret = try privateKey.sharedSecretFromKeyAgreement(with: publicKey)
        return secret.withUnsafeBytes { Data(SHA256.hash(data: Data($0))) }
    }

    static func derive(outgoing: Bool,
                       myE: P256.KeyAgreement.PrivateKey, myS: P256.KeyAgreement.PrivateKey,
                       peerE: P256.KeyAgreement.PublicKey, peerS: P256.KeyAgreement.PublicKey)
    throws -> (send: SymmetricKey, receive: SymmetricKey, code: String) {
        let ee = try dh(myE, peerE)
        let es = try outgoing ? dh(myS, peerE) : dh(myE, peerS)
        let se = try outgoing ? dh(myE, peerS) : dh(myS, peerE)

        let mine = [myE.publicKey.x963Representation, myS.publicKey.x963Representation]
        let theirs = [peerE.x963Representation, peerS.x963Representation]
        var transcript = Data("grimdrop2".utf8)
        for part in outgoing ? mine + theirs : theirs + mine { transcript.append(part) }
        let salt = Data(SHA256.hash(data: transcript))

        let okm = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ee + es + se),
                                         salt: salt, info: Data("grimdrop2 keys".utf8), outputByteCount: 68)
        let bytes = okm.withUnsafeBytes { Data($0) }
        let i2r = SymmetricKey(data: bytes[0..<32])
        let r2i = SymmetricKey(data: bytes[32..<64])
        let number = DropWire.uint32(bytes[64..<68]) % 1_000_000
        let digits = String(format: "%06u", number)
        let code = "\(digits.prefix(3)) \(digits.suffix(3))"
        return outgoing ? (i2r, r2i, code) : (r2i, i2r, code)
    }

    static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func fingerprint(_ publicKey: Data) -> String {
        hex(SHA256.hash(data: publicKey).prefix(16))
    }

    /// This device's identity key, created once and kept in the Keychain.
    static func loadIdentity() -> P256.KeyAgreement.PrivateKey {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "grimdrop.identity",
            kSecAttrAccount as String: "p256",
        ]
        var query = base
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data,
           let key = try? P256.KeyAgreement.PrivateKey(rawRepresentation: data) {
            return key
        }
        let key = P256.KeyAgreement.PrivateKey()
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = key.rawRepresentation
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
        return key
    }
}

final class DropCipher: @unchecked Sendable {      // guarded by DropLink.lock
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sendCounter: UInt64 = 0
    private var receiveCounter: UInt64 = 0

    init(send: SymmetricKey, receive: SymmetricKey) {
        sendKey = send
        receiveKey = receive
    }

    private static func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce {
        var bytes = [UInt8](repeating: 0, count: 12)
        for i in 0..<8 { bytes[4 + i] = UInt8(truncatingIfNeeded: counter >> UInt64(56 - 8 * i)) }
        return try AES.GCM.Nonce(data: bytes)
    }

    /// [length u32][ciphertext][tag 16]
    func seal(_ plaintext: Data) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: sendKey, nonce: Self.nonce(sendCounter))
        sendCounter += 1
        var record = DropWire.bigEndian(UInt32(box.ciphertext.count + 16))
        record.append(box.ciphertext)
        record.append(box.tag)
        return record
    }

    func open(_ body: Data) throws -> Data {
        guard body.count >= 17 else { throw DropError.badFrame }
        let box = try AES.GCM.SealedBox(nonce: Self.nonce(receiveCounter),
                                        ciphertext: body.prefix(body.count - 16),
                                        tag: body.suffix(16))
        let plaintext = try AES.GCM.open(box, using: receiveKey)
        receiveCounter += 1
        return plaintext
    }
}

struct DropHandshake: Sendable {
    let peerName: String
    let fingerprint: String
    let code: String
}

// MARK: - Connection

final class DropLink: @unchecked Sendable {
    let connection: NWConnection
    let isOutgoing: Bool
    private let queue = DispatchQueue(label: "drop.link")
    private let lock = NSLock()
    private var cipher: DropCipher?
    private var peerCaps: [String]?
    private var peerFingerprint: String?
    /// Identity of the other device, once the handshake is done.
    var fingerprint: String? { lock.withLock { peerFingerprint } }

    /// True when the other device understands `cap`, or didn't say (an older version: still worth trying).
    func supports(_ cap: String) -> Bool { lock.withLock { peerCaps?.contains(cap) ?? true } }
    /// True only when the other device listed `cap` (for new kinds an older version would reject).
    func knows(_ cap: String) -> Bool { lock.withLock { peerCaps?.contains(cap) ?? false } }
    private var slots: [String: ReplySlot] = [:]
    private var lastReceived = Date()

    static var bluetoothAudio: Bool {
        #if os(iOS)
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .bluetoothA2DP }
        #else
        false
        #endif
    }
    private var closed = false

    init(_ connection: NWConnection, outgoing: Bool) {
        self.connection = connection
        self.isOutgoing = outgoing
    }

    var isClosed: Bool { lock.withLock { closed } }

    func open() async throws {
        let gate = Gate()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: gate.once { cont.resume() }
                case .failed(let error), .waiting(let error): gate.once { cont.resume(throwing: error) }
                case .cancelled: gate.once { cont.resume(throwing: DropError.closed) }
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    func cancel() {
        let pending: [ReplySlot] = lock.withLock {
            closed = true
            defer { slots = [:] }
            return Array(slots.values)
        }
        pending.forEach { $0.fulfill(.failure(DropError.closed)) }
        connection.cancel()
    }

    // Raw bytes

    private func sendRaw(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            })
        }
    }

    func receive(upTo max: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: max) { data, _, isComplete, error in
                if let data, !data.isEmpty { cont.resume(returning: data) }
                else if let error { cont.resume(throwing: error) }
                else if isComplete { cont.resume(throwing: DropError.closed) }
                else { cont.resume(returning: Data()) }
            }
        }
    }

    func receive(exactly count: Int) async throws -> Data {
        var buffer = Data()
        while buffer.count < count {
            buffer.append(try await receive(upTo: count - buffer.count))
        }
        return buffer
    }

    // Handshake (plaintext hello, then everything is encrypted)

    private func readHello() async throws -> DropWire.Header {
        let head = [UInt8](try await receive(exactly: 5))
        guard head[0] == DropWire.Kind.hello.rawValue else { throw DropError.badFrame }
        let length = Int(DropWire.uint32(head[1...]))
        guard length > 0, length <= DropWire.maxHeader else { throw DropError.badFrame }
        return try JSONDecoder().decode(DropWire.Header.self, from: try await receive(exactly: length))
    }

    func handshake(identity: P256.KeyAgreement.PrivateKey, name: String) async throws -> DropHandshake {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let hello = DropWire.frame(.hello, .init(name: name, v: DropWire.version,
                                                 e: ephemeral.publicKey.x963Representation.base64EncodedString(),
                                                 s: identity.publicKey.x963Representation.base64EncodedString(),
                                                 caps: DropWire.capabilities))
        let theirs: DropWire.Header
        if isOutgoing {
            try await sendRaw(hello)
            theirs = try await readHello()
        } else {
            theirs = try await readHello()
            try await sendRaw(hello)
        }

        guard let peerName = theirs.name, !peerName.isEmpty else { throw DropError.badFrame }
        guard (theirs.v ?? 1) >= 2,
              let e = theirs.e.flatMap({ Data(base64Encoded: $0) }),
              let s = theirs.s.flatMap({ Data(base64Encoded: $0) })
        else { throw DropError.outdated(peerName) }

        let keys = try DropCrypto.derive(outgoing: isOutgoing, myE: ephemeral, myS: identity,
                                         peerE: try P256.KeyAgreement.PublicKey(x963Representation: e),
                                         peerS: try P256.KeyAgreement.PublicKey(x963Representation: s))
        lock.withLock {
            cipher = DropCipher(send: keys.send, receive: keys.receive)
            lastReceived = Date()
            peerCaps = theirs.caps
            peerFingerprint = DropCrypto.fingerprint(s)
        }
        return DropHandshake(peerName: peerName, fingerprint: DropCrypto.fingerprint(s), code: keys.code)
    }

    // Encrypted records

    private func sendRecord(_ plaintext: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            // Seal and enqueue under one lock so nonces go out in counter order.
            let failure: Error? = lock.withLock {
                guard let cipher, !closed else { return DropError.closed }
                do {
                    let record = try cipher.seal(plaintext)
                    connection.send(content: record, completion: .contentProcessed { error in
                        if let error { cont.resume(throwing: error) } else { cont.resume() }
                    })
                    return nil
                } catch {
                    return error
                }
            }
            if let failure { cont.resume(throwing: failure) }
        }
    }

    func send(_ kind: DropWire.Kind, _ header: DropWire.Header = .init()) async throws {
        try await sendRecord(DropWire.message(kind, header))
    }

    func sendData(_ bytes: Data) async throws {
        var plaintext = Data([DropWire.Kind.data.rawValue])
        plaintext.append(bytes)
        try await sendRecord(plaintext)
    }

    /// Phone microphone (DropMic.swift): sealed and queued right away, so packets leave in call order.
    func sendAudio(_ pcm: Data, completion: @escaping @Sendable (Error?) -> Void) {
        var plaintext = Data([DropWire.Kind.audio.rawValue])
        plaintext.append(pcm)
        let failure: Error? = lock.withLock {
            guard let cipher, !closed else { return DropError.closed }
            do {
                let record = try cipher.seal(plaintext)
                connection.send(content: record, completion: .contentProcessed { completion($0) })
                return nil
            } catch {
                return error
            }
        }
        if let failure { completion(failure) }
    }

    func readMessage() async throws -> DropMessage {
        let length = Int(DropWire.uint32(try await receive(exactly: 4)))
        guard length >= 17, length <= DropWire.maxRecord else { throw DropError.badFrame }
        let body = try await receive(exactly: length)
        let plaintext: Data = try lock.withLock {
            guard let cipher else { throw DropError.closed }
            do {
                let plain = try cipher.open(body)
                lastReceived = Date()
                return plain
            } catch {
                throw DropError.tampered
            }
        }
        guard let first = plaintext.first, let kind = DropWire.Kind(rawValue: first) else { throw DropError.badFrame }
        let rest = Data(plaintext.dropFirst())
        if kind == .data { return .data(rest) }
        let header = rest.isEmpty ? DropWire.Header() : try JSONDecoder().decode(DropWire.Header.self, from: rest)
        return .control(kind, header)
    }

    // Replies to offers (ready/reject) and ends (done/failed)

    /// Register before sending the message the reply answers.
    func expectReply(_ id: String) -> ReplySlot {
        let slot = ReplySlot()
        let isClosed: Bool = lock.withLock {
            if !closed { slots[id] = slot }
            return closed
        }
        if isClosed { slot.fulfill(.failure(DropError.closed)) }
        return slot
    }

    func deliver(_ id: String, _ kind: DropWire.Kind, _ header: DropWire.Header) {
        let slot = lock.withLock { slots.removeValue(forKey: id) }
        slot?.fulfill(.success((kind, header)))
    }

    /// Pings every 5 s (15 s while audio plays over Bluetooth, since Wi-Fi bursts share the
    /// radio and make it drop); drops the connection after 45 s without hearing anything.
    func heartbeat() async {
        while !isClosed {
            do { try await Task.sleep(for: .seconds(Self.bluetoothAudio ? 15 : 5)) } catch { return }
            let idle = lock.withLock { Date().timeIntervalSince(lastReceived) }
            if idle > 45 { cancel(); return }
            try? await send(.ping)
        }
    }
}

final class ReplySlot: @unchecked Sendable {
    typealias Reply = (DropWire.Kind, DropWire.Header)
    private let lock = NSLock()
    private var result: Result<Reply, Error>?
    private var waiter: CheckedContinuation<Reply, Error>?

    func fulfill(_ value: Result<Reply, Error>) {
        let waiter: CheckedContinuation<Reply, Error>? = lock.withLock {
            if let w = self.waiter { self.waiter = nil; return w }
            if result == nil { result = value }
            return nil
        }
        waiter?.resume(with: value)
    }

    func wait() async throws -> Reply {
        try await withCheckedThrowingContinuation { cont in
            let ready: Result<Reply, Error>? = lock.withLock {
                if let r = result { result = nil; return r }
                waiter = cont
                return nil
            }
            if let ready { cont.resume(with: ready) }
        }
    }
}

private final class Gate: @unchecked Sendable {
    private var fired = false
    private let lock = NSLock()

    func once(_ body: () -> Void) {
        let first: Bool = lock.withLock {
            defer { fired = true }
            return !fired
        }
        if first { body() }
    }
}

private final class IncomingFile {
    let id: String
    let name: String
    let size: Int64
    let transfer: UUID
    let tmp: URL
    let handle: FileHandle
    var received: Int64 = 0
    var hasher = SHA256()
    var lastReport = Date.distantPast

    init(id: String, name: String, size: Int64, transfer: UUID, tmp: URL, handle: FileHandle) {
        self.id = id; self.name = name; self.size = size
        self.transfer = transfer; self.tmp = tmp; self.handle = handle
    }

    func discard() {
        try? handle.close()
        try? FileManager.default.removeItem(at: tmp)
    }
}

// MARK: - Session

@MainActor
final class DropSession: ObservableObject {
    static let shared = DropSession()
    static let serviceType = DropWire.serviceType

    @Published private(set) var nearby: [DropPeer] = []
    @Published private(set) var connected: [DropPeer] = []
    @Published private(set) var connecting: Set<DropPeer> = []
    @Published private(set) var transfers: [DropTransfer] = []
    @Published private(set) var isRunning = false
    @Published var pendingInvite: DropInvite?
    @Published var lastError: String?
    /// Last text received from another device's clipboard.
    @Published private(set) var lastClip: DropClip?
    /// Keep Drop on while the app is open, so clipboard text from other devices arrives.
    @Published var clipboardSync: Bool = UserDefaults.standard.object(forKey: "drop.clipboardSync") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(clipboardSync, forKey: "drop.clipboardSync")
            if clipboardSync { start() }
        }
    }

    /// Where received files are saved. Set before `start()`.
    nonisolated(unsafe) var receiveDirectory: URL = FileManager.default.temporaryDirectory
    /// Called on the main actor after a file was saved.
    var onFileReceived: (@MainActor (URL) -> Void)?
    /// Called on the main actor after clipboard text was received (and put on the clipboard).
    var onClipReceived: (@MainActor (DropClip) -> Void)?
    /// Called on the main actor when a device connected (its name).
    var onConnected: (@MainActor (String) -> Void)?
    /// A countdown list from a paired PC (its text, the PC's name). Returns why it was refused, or nil. (CountdownSync.swift)
    var onCountdowns: (@MainActor (String, String) -> String?)?
    /// false while a Shortcut runs in the background: unpaired devices are declined instead of asking.
    private var interactive = true

    nonisolated let deviceName: String
    private nonisolated let identity: P256.KeyAgreement.PrivateKey

    private var listener: NWListener?
    private var browser: NWBrowser?
    private var endpoints: [String: NWEndpoint] = [:]
    private var links: [String: DropLink] = [:]
    private var sendQueues: [String: Task<Void, Never>] = [:]
    private var autoInvited: Set<String> = []
    private let trustKey = "drop.pairedKeys"           // [fingerprint: device name]

    private init() {
        deviceName = String(Self.currentDeviceName().prefix(40))
        identity = DropCrypto.loadIdentity()
        #if os(iOS)
        Task { @MainActor in DropKeepAlive.shared.resumeIfEnabled() }
        #endif
    }

    private static func currentDeviceName() -> String {
        #if os(iOS)
        return UIDevice.current.name
        #else
        return Host.current().localizedName ?? "Mac"
        #endif
    }

    /// TCP that may also use Apple's peer-to-peer Wi-Fi (iPhone ⇄ Mac without a shared network).
    private nonisolated static func parameters() -> NWParameters {
        let parameters = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        parameters.includePeerToPeer = true
        return parameters
    }

    // MARK: Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        lastError = nil
        recoverAttempts = 0
        startListener()
        startBrowser()
    }

    // Bonjour (mDNSResponder) can drop Grim's registration or browse, e.g. after a long time in the background
    // with "Keep running", a Wi-Fi change or the daemon restarting (DNS errors like -65569 / -65573). A failed
    // NWListener / NWBrowser never recovers by itself, so it's rebuilt with a short backoff; existing links stay up.

    private func startListener() {
        do {
            let listener = try NWListener(using: Self.parameters())
            listener.service = NWListener.Service(name: deviceName, type: DropWire.serviceType)
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.accept(connection) }
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                MainActor.assumeIsolated {
                    guard let self, let listener, self.listener === listener else { return }
                    switch state {
                    case .ready: self.recovered()
                    case .failed(let error): self.recover(.listener, after: error)
                    default: break
                    }
                }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            recover(.listener, after: error)
        }
    }

    private func startBrowser() {
        let browser = NWBrowser(for: .bonjour(type: DropWire.serviceType, domain: nil), using: Self.parameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.updateNearby(results) }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            MainActor.assumeIsolated {
                guard let self, let browser, self.browser === browser else { return }
                switch state {
                case .ready: self.recovered()
                case .failed(let error): self.recover(.browser, after: error)
                case .waiting(let error):
                    if case .dns(let code) = error, code == -65570 {   // kDNSServiceErr_PolicyDenied
                        self.lastError = "Allow Local Network access for Grim in Settings › Privacy & Security › Local Network."
                    }
                default: break
                }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    private enum BonjourPart { case listener, browser }
    private var recoverAttempts = 0
    private var recoverTasks: [BonjourPart: Task<Void, Never>] = [:]

    private func recover(_ part: BonjourPart, after error: Error) {
        switch part {
        case .listener: listener?.cancel(); listener = nil
        case .browser: browser?.cancel(); browser = nil
        }
        guard isRunning, recoverTasks[part] == nil else { return }
        recoverAttempts += 1
        // Only bother the person once it keeps failing; the first retries are usually enough.
        if recoverAttempts >= 4 {
            lastError = "Drop lost its network connection (\(Self.describe(error))). Retrying…"
        }
        let delay = min(pow(2, Double(min(recoverAttempts, 5))) * 0.5, 15)     // 1, 2, 4, 8, 15 s
        recoverTasks[part] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self else { return }
            self.recoverTasks[part] = nil
            guard self.isRunning else { return }
            switch part {
            case .listener: if self.listener == nil { self.startListener() }
            case .browser: if self.browser == nil { self.startBrowser() }
            }
        }
    }

    private func recovered() {
        guard listener?.state == .ready, browser?.state == .ready else { return }
        if recoverAttempts > 0, lastError?.hasPrefix("Drop lost its network connection") == true { lastError = nil }
        recoverAttempts = 0
    }

    /// Rebuilds whatever failed right away (app back in front).
    private func recoverNow() {
        guard isRunning else { return }
        for task in recoverTasks.values { task.cancel() }
        recoverTasks = [:]
        if listener == nil { startListener() }
        if browser == nil { startBrowser() }
    }

    private nonisolated static func describe(_ error: Error) -> String {
        if let nw = error as? NWError, case .dns(let code) = nw { return "Bonjour \(code)" }
        return error.localizedDescription
    }

    func stop() {
        guard isRunning else { return }
        for task in recoverTasks.values { task.cancel() }
        recoverTasks = [:]
        listener?.cancel(); listener = nil
        browser?.cancel(); browser = nil
        for link in links.values { link.cancel() }
        links = [:]
        sendQueues = [:]
        endpoints = [:]
        autoInvited = []
        if let invite = pendingInvite {
            pendingInvite = nil
            invite.reply(.decline)
        }
        nearby = []
        connected = []
        connecting = []
        isRunning = false
    }

    /// App came to the foreground: start listening if clipboard sync is on.
    func appBecameActive() {
        if clipboardSync { start() }
        recoverNow()
    }

    /// App went to the background: iOS suspends it anyway, so stop unless a file is still moving.
    func appEnteredBackground() {
        if !transfers.contains(where: { $0.state == .active }) { stop() }
    }

    func invite(_ peer: DropPeer) {
        guard links[peer.displayName] == nil, !connecting.contains(peer),
              let endpoint = endpoints[peer.displayName] else { return }
        connecting.insert(peer)
        let link = DropLink(NWConnection(to: endpoint, using: Self.parameters()), outgoing: true)
        let timeout = Self.timeout(link)
        Task {
            do {
                try await link.open()
                let handshake = try await link.handshake(identity: identity, name: deviceName)
                try await confirm(link, handshake)
                attach(link, to: peer.displayName)
            } catch {
                link.cancel()
                report(error)
            }
            timeout.cancel()
            connecting.remove(peer)
        }
    }

    func respond(_ invite: DropInvite, accept: Bool, remember: Bool) {
        if pendingInvite?.id == invite.id { pendingInvite = nil }
        invite.reply(accept ? (remember ? .alwaysAllow : .allowOnce) : .decline)
    }

    func clearFinished() { transfers.removeAll { $0.state != .active } }

    /// Every device will ask for the pairing code again.
    func forgetPairedDevices() { UserDefaults.standard.removeObject(forKey: trustKey) }

    private func isTrusted(_ fingerprint: String) -> Bool {
        UserDefaults.standard.dictionary(forKey: trustKey)?[fingerprint] != nil
    }

    private func trust(_ fingerprint: String, name: String) {
        var paired = UserDefaults.standard.dictionary(forKey: trustKey) ?? [:]
        paired[fingerprint] = name
        UserDefaults.standard.set(paired, forKey: trustKey)
    }

    private func report(_ error: Error) {
        guard let error = error as? DropError else { return }
        switch error {
        case .declined, .outdated, .tampered: lastError = error.localizedDescription
        default: break
        }
    }

    private static func timeout(_ link: DropLink) -> Task<Void, Never> {
        Task { do { try await Task.sleep(for: .seconds(90)); link.cancel() } catch {} }
    }

    // MARK: Discovery

    private func updateNearby(_ results: Set<NWBrowser.Result>) {
        var found: [String: NWEndpoint] = [:]
        for result in results {
            if case let .service(name, _, _, _) = result.endpoint, name != deviceName {
                found[name] = result.endpoint
            }
        }
        endpoints = found
        nearby = found.keys.sorted().map(DropPeer.init(displayName:))
        autoInvited.formIntersection(found.keys)
        for peer in nearby where DropWire.precedes(deviceName, peer.displayName) && !autoInvited.contains(peer.displayName) {
            autoInvited.insert(peer.displayName)
            invite(peer)
        }
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        let link = DropLink(connection, outgoing: false)
        let timeout = Self.timeout(link)
        Task {
            do {
                try await link.open()
                let handshake = try await link.handshake(identity: identity, name: deviceName)
                try await confirm(link, handshake)
                attach(link, to: handshake.peerName)
            } catch {
                link.cancel()
                report(error)
            }
            timeout.cancel()
        }
    }

    /// Paired devices connect silently. Otherwise both users compare the code and allow.
    private func confirm(_ link: DropLink, _ handshake: DropHandshake) async throws {
        let answer: DropAnswer
        if isTrusted(handshake.fingerprint) {
            answer = .allowOnce
        } else if !interactive {
            answer = .decline                            // no one to ask (Shortcut in the background)
        } else {
            answer = await ask(DropPeer(displayName: handshake.peerName), code: handshake.code)
        }
        try await link.send(answer == .decline ? .decline : .accept)
        guard answer != .decline else { throw DropError.cancelled }
        guard case .control(.accept, _) = try await link.readMessage() else {
            throw DropError.declined(handshake.peerName)
        }
        if answer == .alwaysAllow { trust(handshake.fingerprint, name: handshake.peerName) }
    }

    private func ask(_ peer: DropPeer, code: String) async -> DropAnswer {
        if let older = pendingInvite {                 // one prompt at a time
            pendingInvite = nil
            older.reply(.decline)
        }
        return await withCheckedContinuation { cont in
            var answered = false
            pendingInvite = DropInvite(peer: peer, code: code) { answer in
                guard !answered else { return }
                answered = true
                cont.resume(returning: answer)
            }
        }
    }

    private func attach(_ link: DropLink, to name: String) {
        if let old = links[name], old !== link {
            // Both sides dialed at once: keep the connection opened by the lower name.
            let iShouldDial = DropWire.precedes(deviceName, name)
            if link.isOutgoing != iShouldDial && old.isOutgoing == iShouldDial {
                link.cancel()
                return
            }
            old.cancel()
        }
        links[name] = link
        let peer = DropPeer(displayName: name)
        connecting.remove(peer)
        if !connected.contains(peer) { connected.append(peer) }
        Task.detached { [weak self] in await self?.readLoop(link, from: name) }
        Task.detached { await link.heartbeat() }
        startStatusUpdates()
        Task { await self.pushStatus(to: [link]) }
        onConnected?(name)
    }

    private func detach(_ link: DropLink, from name: String) {
        link.cancel()
        guard links[name] === link else { return }
        links[name] = nil
        sendQueues[name] = nil
        connected.removeAll { $0.displayName == name }
    }

    // MARK: PC power

    /// PCs that sent their network info (from a previous connection), by device name.
    @Published private(set) var wakeInfo: [String: DropWakeInfo] = DropWakeInfo.load()

    fileprivate func saveWakeInfo(_ info: DropWakeInfo, for peer: String) {
        wakeInfo[peer] = info
        DropWakeInfo.save(wakeInfo)
    }

    func forgetWakeInfo(_ peer: String) {
        wakeInfo[peer] = nil
        DropWakeInfo.save(wakeInfo)
    }

    func isConnected(_ name: String) -> Bool { links[name] != nil }

    /// Whether a connected device understands a request kind ("power", "stats", "list"…). False when not connected.
    func supports(_ cap: String, on name: String) -> Bool { links[name]?.supports(cap) ?? false }

    // MARK: Countdowns (CountdownSync.swift)

    /// True only when the device said it understands `cap`.
    func knows(_ cap: String, on name: String) -> Bool { links[name]?.knows(cap) ?? false }
    /// Identity of a connected device that is paired ("Always Allow"), else nil.
    func fingerprint(of name: String) -> String? { links[name]?.fingerprint.flatMap { isTrusted($0) ? $0 : nil } }

    func pushCountdowns(_ text: String, to name: String) async throws {
        try await request(.countdowns, .init(name: "push", text: text), to: name, timeout: 10)
    }

    func pullCountdowns(part: Int, from name: String) async throws -> (text: String, parts: Int) {
        let answer = try await request(.countdowns, .init(name: "pull", size: Int64(part)), to: name, timeout: 10)
        return (answer.text ?? "{\"events\":[]}", Int(answer.size ?? 1))
    }

    private func receiveCountdowns(_ text: String?, from name: String) -> String? {
        guard fingerprint(of: name) != nil else { return "Pair this PC with “Always Allow” on \(deviceName) first." }
        guard let text, let onCountdowns else { return "Countdowns aren't ready on \(deviceName)." }
        return onCountdowns(text, name)
    }

    // MARK: Remote control (PCRemote.swift)

    /// "state", or turns remote control "on" or "off" on the PC. The answer is its state as JSON.
    func remote(_ wish: String, on name: String) async throws -> String {
        try await request(.remote, .init(name: wish), to: name, timeout: 10).text ?? ""
    }

    // MARK: Phone microphone (DropMic.swift)

    /// True when the PC's Grim can receive this iPhone's microphone.
    func micAvailable(on name: String) -> Bool { links[name]?.knows("mic") ?? false }
    /// The link DropMic streams audio records on.
    func micLink(_ name: String) -> DropLink? { links[name] }
    /// "start" (the PC opens its virtual cable) or "stop".
    func micControl(_ action: String, on name: String) async throws {
        try await request(.mic, .init(name: action, rate: action == "start" ? 48_000 : nil), to: name, timeout: 8)
    }

    /// A connected device that serves PC controls (or an older one that didn't say). Macs and iPhones list only clip/info/alert.
    func isPC(_ name: String) -> Bool {
        guard let link = links[name] else { return false }
        return ["power", "stats", "shot", "boost"].contains(where: link.supports)   // not "list": iPhones answer it too
    }

    private func outdated(_ name: String) -> DropError {
        .rejected("\(name) runs an older Grim. Update Grim on it to use this.")
    }

    /// Sends a power command (shutdown, restart, sleep, lock, cancel) to a connected PC.
    func sendPower(_ action: DropPowerAction, to name: String) async throws {
        guard let link = links[name] else { throw DropError.notConnectedTo(name) }
        if !link.supports("power") { throw outdated(name) }
        let id = UUID().uuidString
        let reply = link.expectReply(id)
        let timer = Task {
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            reply.fulfill(.failure(DropError.timedOut))
        }
        defer { timer.cancel() }
        try await link.send(.power, .init(name: action.rawValue, id: id))
        let (kind, header) = try await reply.wait()
        if kind != .done { throw DropError.rejected(header.reason ?? "\(name) refused.") }
    }

    /// For Shortcuts while Grim is closed: connects to paired devices only, sends, then stops.
    func sendPowerInBackground(_ action: DropPowerAction, timeout seconds: Double = 15) async throws -> String {
        let wasRunning = isRunning
        interactive = false
        start()
        defer {
            interactive = true
            if !wasRunning && !transfers.contains(where: { $0.state == .active }) { stop() }
        }
        var tried: Set<String> = []
        let deadline = Date().addingTimeInterval(seconds)
        while connected.isEmpty && Date() < deadline {
            for peer in nearby where !tried.contains(peer.displayName) {
                tried.insert(peer.displayName)
                invite(peer)
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        guard let target = connected.first(where: { wakeInfo[$0.displayName] != nil }) ?? connected.first
        else { throw DropError.noPairedDevice }
        try await sendPower(action, to: target.displayName)
        return target.displayName
    }

    // MARK: PC monitoring

    /// Latest status per PC, from `refreshStats`.
    @Published private(set) var pcStats: [String: DropPCStats] = [:]
    /// The newest screenshot asked for with `requestScreenshot`.
    @Published var lastScreenshot: DropScreenshot?
    private var expectingShot: Set<String> = []

    /// Asks a connected PC for CPU / RAM / GPU status.
    @discardableResult
    func refreshStats(from name: String) async throws -> DropPCStats {
        let reply = try await request(.stats, to: name)
        guard let stats = reply.stats else { throw DropError.rejected("\(name) sent no status. Update Drop on the PC.") }
        pcStats[name] = stats
        return stats
    }

    /// The PC replies, then sends the JPEG as a normal file; it shows up in `lastScreenshot`.
    func requestScreenshot(from name: String) async throws {
        expectingShot.insert(name)
        do { try await request(.shot, to: name, timeout: 15) }
        catch { expectingShot.remove(name); throw error }
    }

    /// Game Boost on the PC: "boost" closes unneeded apps, "reopen" brings them back. Returns the PC's summary.
    func gameBoost(_ action: String, on name: String) async throws -> String {
        let reply = try await request(.boost, .init(name: action), to: name, timeout: 45)
        return reply.text ?? "Done."
    }

    // MARK: PC files

    /// The newest file asked for with `fetchFromPC`, once it arrived.
    @Published var lastDownload: DropDownload?
    private var expectingFetch: [String: Set<String>] = [:]     // peer → file names on the way

    /// Lists a folder on the PC ("" = the places it allows). Windows paths, joined with `pcPath`.
    func listPC(_ path: String, on name: String) async throws -> (path: String, entries: [DropFSEntry], note: String?) {
        let reply = try await request(.list, .init(name: path), to: name, timeout: 20)
        return (reply.path ?? path, reply.entries ?? [], reply.text)
    }

    /// Asks the PC to send a file (folders come as .zip); it shows up in `lastDownload` and the Mac Drop folder.
    func fetchFromPC(_ path: String, isFolder: Bool, on name: String) async throws {
        let last = path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? path
        let expected = isFolder ? last + ".zip" : last
        expectingFetch[name, default: []].insert(expected)
        do { try await request(.fetch, .init(name: path), to: name, timeout: 20) }
        catch { expectingFetch[name]?.remove(expected); throw error }
    }

    nonisolated static func pcPath(_ folder: String, _ child: String) -> String {
        folder.hasSuffix("\\") ? folder + child : folder + "\\" + child
    }

    /// Sends `kind` with a new id and waits for done (returned) or failed (thrown).
    @discardableResult
    private func request(_ kind: DropWire.Kind, _ header: DropWire.Header = .init(), to name: String,
                         timeout seconds: Double = 8) async throws -> DropWire.Header {
        guard let link = links[name] else { throw DropError.notConnectedTo(name) }
        if let cap = kind.capability, !link.supports(cap) { throw outdated(name) }
        var header = header
        let id = UUID().uuidString
        header.id = id
        let reply = link.expectReply(id)
        let timer = Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            reply.fulfill(.failure(DropError.rejected("\(name) didn't answer. Update Drop on the PC.")))
        }
        defer { timer.cancel() }
        try await link.send(kind, header)
        let (result, answer) = try await reply.wait()
        if result != .done { throw DropError.rejected(answer.reason ?? "\(name) refused.") }
        return answer
    }

    private func received(_ url: URL, from peer: String, offered: String) {
        if expectingFetch[peer]?.remove(offered) != nil {
            lastDownload = DropDownload(url: url, peer: peer)
        }
        if expectingShot.contains(peer), url.lastPathComponent.hasPrefix("PC Screenshot") {
            expectingShot.remove(peer)
            lastScreenshot = DropScreenshot(url: url, peer: peer, date: Date())
            if !DropNotifier.appIsInFront { DropNotifier.post("Screenshot from \(peer)", "Open Grim to see it.") }
        }
        onFileReceived?(url)
    }

    /// Wake-on-LAN: sends the magic packet for a PC that was seen before.
    func wake(_ name: String) throws {
        guard let info = wakeInfo[name] else { throw DropError.noWakeInfo(name) }
        try WakeOnLAN.send(macs: info.macs, broadcast: info.broadcast)
    }

    // MARK: Clipboard

    /// Sends text to every connected device; returns the names that confirmed it.
    @discardableResult
    func sendClipboard(_ text: String) async -> [String] {
        let value = DropClipboard.fit(text)
        let stamp = Int64(Date().timeIntervalSince1970 * 1000)
        var delivered: [String] = []
        for (name, link) in links {
            let id = UUID().uuidString
            let reply = link.expectReply(id)
            let timer = Task {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                reply.fulfill(.failure(DropError.timedOut))
            }
            do {
                try await link.send(.clip, .init(id: id, text: value, ts: stamp))
                let (kind, _) = try await reply.wait()
                if kind == .done { delivered.append(name) }
            } catch {}
            timer.cancel()
        }
        return delivered
    }

    /// For Shortcuts / Back Tap while Grim is closed: connects to paired devices only, sends, then stops.
    func sendClipboardInBackground(_ text: String, timeout seconds: Double = 15) async throws -> [String] {
        let wasRunning = isRunning
        interactive = false
        start()
        defer {
            interactive = true
            if !wasRunning && !transfers.contains(where: { $0.state == .active }) { stop() }
        }

        var tried: Set<String> = []
        let deadline = Date().addingTimeInterval(seconds)
        while connected.isEmpty && Date() < deadline {
            for peer in nearby where !tried.contains(peer.displayName) {
                tried.insert(peer.displayName)
                invite(peer)
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        guard !connected.isEmpty else { throw DropError.noPairedDevice }
        let names = await sendClipboard(text)
        guard !names.isEmpty else { throw DropError.timedOut }
        return names
    }

    /// Puts received text on the clipboard, unless it is a copy we already applied (sent again on reconnect).
    private func receiveClip(_ text: String, from peer: String, ts: Int64?) {
        let key = "drop.lastClipTs"
        var applied = UserDefaults.standard.dictionary(forKey: key) as? [String: Int64] ?? [:]
        if let ts, let seen = applied[peer], ts <= seen { return }
        if let ts { applied[peer] = ts; UserDefaults.standard.set(applied, forKey: key) }

        let clip = DropClip(text: text, from: peer,
                            date: ts.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? Date())
        lastClip = clip
        DropClipboard.write(text)
        onClipReceived?(clip)
    }

    // MARK: Sending

    /// Sends one file to every peer in `peers`. `cleanup` runs once all of them finished
    /// (use it to release security-scoped access or delete a temp zip).
    func send(_ url: URL, to peers: [DropPeer], cleanup: (@MainActor () -> Void)? = nil) {
        guard !peers.isEmpty else { cleanup?(); return }
        var remaining = peers.count
        for peer in peers {
            sendOne(url, to: peer) {
                remaining -= 1
                if remaining == 0 { cleanup?() }
            }
        }
    }

    private func sendOne(_ url: URL, to peer: DropPeer, done: @escaping @MainActor () -> Void) {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        var t = DropTransfer(id: UUID(), name: url.lastPathComponent, peer: peer.displayName, direction: .sending)

        guard exists, !isDir.boolValue, let link = links[peer.displayName] else {
            t.state = .failed(!exists ? "File not found."
                              : isDir.boolValue ? "Folders can't be sent — zip it first."
                              : DropError.notConnected.localizedDescription)
            transfers.insert(t, at: 0)
            done()
            return
        }

        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        transfers.insert(t, at: 0)
        let id = t.id
        let name = peer.displayName

        enqueue(name) { [weak self] in
            guard let self else { done(); return }
            do {
                try await Task.detached {
                    try await DropSession.stream(url, size: size, over: link) { fraction in
                        await MainActor.run { self.update(id, fraction: fraction) }
                    }
                }.value
                finish(id, failure: nil)
            } catch DropError.rejected(let reason) {
                finish(id, failure: reason)              // the connection is still fine
            } catch {
                finish(id, failure: error.localizedDescription)
                detach(link, from: name)
            }
            done()
        }
    }

    /// Files to the same device go one after another.
    private func enqueue(_ peer: String, _ job: @escaping @MainActor () async -> Void) {
        let previous = sendQueues[peer]
        sendQueues[peer] = Task { await previous?.value; await job() }
    }

    /// offer → ready/reject → data… → end(sha256) → done/failed
    nonisolated private static func stream(_ url: URL, size: Int64, over link: DropLink,
                                           progress: @escaping @Sendable (Double) async -> Void) async throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let id = UUID().uuidString

        let offerReply = link.expectReply(id)
        try await link.send(.offer, .init(name: url.lastPathComponent, size: size, id: id))
        let (answer, answerHeader) = try await offerReply.wait()
        guard answer == .ready else { throw DropError.rejected(answerHeader.reason ?? "The other device refused the file.") }

        var hasher = SHA256()
        var sent: Int64 = 0
        var lastReport = Date.distantPast
        while sent < size {
            guard let chunk = try handle.read(upToCount: Int(min(Int64(DropWire.chunk), size - sent))), !chunk.isEmpty
            else { throw CocoaError(.fileReadUnknown) }
            hasher.update(data: chunk)
            try await link.sendData(chunk)
            sent += Int64(chunk.count)
            if Date().timeIntervalSince(lastReport) > 0.1 {
                lastReport = Date()
                await progress(Double(sent) / Double(size))
            }
        }

        let endReply = link.expectReply(id)
        try await link.send(.end, .init(id: id, sha: DropCrypto.hex(hasher.finalize())))
        let (result, resultHeader) = try await endReply.wait()
        guard result == .done else { throw DropError.rejected(resultHeader.reason ?? "The other device couldn't save the file.") }
    }

    // MARK: Receiving

    nonisolated private func readLoop(_ link: DropLink, from peer: String) async {
        var incoming: IncomingFile?
        do {
            while true {
                switch try await link.readMessage() {
                case .control(.offer, let header):
                    guard incoming == nil, let id = header.id, let name = header.name, !name.isEmpty,
                          let size = header.size, size >= 0 else { throw DropError.badFrame }
                    incoming = try await beginReceiving(id: id, name: name, size: size, from: peer, over: link)

                case .data(let bytes):
                    guard let file = incoming else { throw DropError.badFrame }
                    file.received += Int64(bytes.count)
                    guard file.received <= file.size else { throw DropError.badFrame }
                    try file.handle.write(contentsOf: bytes)
                    file.hasher.update(data: bytes)
                    if Date().timeIntervalSince(file.lastReport) > 0.1 {
                        file.lastReport = Date()
                        let fraction = Double(file.received) / Double(max(file.size, 1))
                        let id = file.transfer
                        await MainActor.run { self.update(id, fraction: fraction) }
                    }

                case .control(.end, let header):
                    guard let file = incoming, header.id == file.id else { throw DropError.badFrame }
                    incoming = nil
                    try await endReceiving(file, sha: header.sha, from: peer, over: link)

                case .control(.clip, let header):
                    guard let text = header.text else { throw DropError.badFrame }
                    let ts = header.ts
                    await MainActor.run { self.receiveClip(text, from: peer, ts: ts) }
                    if let id = header.id { try await link.send(.done, .init(id: id)) }

                case .control(.info, let header):
                    if let macs = header.macs, !macs.isEmpty {
                        let info = DropWakeInfo(name: header.name ?? peer, macs: macs, broadcast: header.bcast)
                        await MainActor.run { self.saveWakeInfo(info, for: peer) }
                    }

                case .control(.countdowns, let header):
                    let text = header.name == "push" ? header.text : nil
                    let refusal = await MainActor.run { self.receiveCountdowns(text, from: peer) }
                    if let id = header.id { try await link.send(refusal == nil ? .done : .failed, .init(id: id, reason: refusal)) }

                case .control(.search, let header):
                    try await answerSearch(header, over: link)

                case .control(.list, let header):
                    try await answerList(header, over: link)

                case .control(.fetch, let header):
                    try await answerFetch(header, over: link, from: peer)

                case .control(.alert, let header):
                    let title = header.name ?? peer
                    let body = header.text ?? ""
                    await MainActor.run { DropNotifier.post(title, body) }

                case .control(let kind, let header) where [.ready, .reject, .done, .failed].contains(kind):
                    if let id = header.id { link.deliver(id, kind, header) }

                case .control:
                    continue                             // ping and anything unknown
                }
            }
        } catch {
            if let file = incoming {
                file.discard()
                let id = file.transfer
                let message = error.localizedDescription
                await MainActor.run { self.finish(id, failure: message) }
            }
            await MainActor.run { self.detach(link, from: peer) }
        }
    }

    nonisolated private func beginReceiving(id: String, name: String, size: Int64, from peer: String,
                                            over link: DropLink) async throws -> IncomingFile? {
        guard Self.hasRoom(for: size, in: receiveDirectory) else {
            try await link.send(.reject, .init(id: id, reason: "Not enough free space on \(deviceName)."))
            await MainActor.run {
                var t = DropTransfer(id: UUID(), name: name, peer: peer, direction: .receiving)
                t.state = .failed("Not enough free space.")
                self.transfers.insert(t, at: 0)
            }
            return nil
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("drop-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: tmp.path, contents: nil) else {
            try await link.send(.reject, .init(id: id, reason: "\(deviceName) couldn't create the file."))
            return nil
        }
        let handle = try FileHandle(forWritingTo: tmp)
        let transfer = await MainActor.run {
            let t = DropTransfer(id: UUID(), name: name, peer: peer, direction: .receiving)
            self.transfers.insert(t, at: 0)
            return t.id
        }
        try await link.send(.ready, .init(id: id))
        return IncomingFile(id: id, name: name, size: size, transfer: transfer, tmp: tmp, handle: handle)
    }

    nonisolated private func endReceiving(_ file: IncomingFile, sha: String?, from peer: String, over link: DropLink) async throws {
        try? file.handle.close()
        let digest = DropCrypto.hex(file.hasher.finalize())
        let id = file.transfer

        var failure: String?
        var saved: URL?
        if file.received != file.size || sha?.lowercased() != digest {
            failure = "The file was damaged in transit."
        } else {
            do { saved = try Self.store(file.tmp, named: file.name, in: receiveDirectory) }
            catch { failure = error.localizedDescription }
        }

        if let failure {
            try? FileManager.default.removeItem(at: file.tmp)
            await MainActor.run { self.finish(id, failure: failure) }
            try await link.send(.failed, .init(id: file.id, reason: "\(deviceName): \(failure)"))
        } else if let saved {
            await MainActor.run {
                self.finish(id, failure: nil)
                self.received(saved, from: peer, offered: file.name)
            }
            try await link.send(.done, .init(id: file.id))
        }
    }

    nonisolated static func hasRoom(for size: Int64, in dir: URL) -> Bool {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let free = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage else { return true }
        return free > size + 50_000_000
    }

    // MARK: This iPhone's files, browsed from a PC

    /// Lets a connected (paired) PC browse Library (the app's Documents) and download from it. Off until turned on.
    @Published var allowFileBrowsing: Bool = UserDefaults.standard.bool(forKey: "drop.allowFiles") {
        didSet { UserDefaults.standard.set(allowFileBrowsing, forKey: "drop.allowFiles") }
    }

    nonisolated private static var filesRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .resolvingSymlinksInPath().standardizedFileURL
    }

    nonisolated private var filesRefusal: String? {
        UserDefaults.standard.bool(forKey: "drop.allowFiles") ? nil
            : "File access is off on \(deviceName). Turn it on in Grim › Library › Mac Drop."
    }

    /// "/Movies/clip.mp4" → the file inside Library, or nil if it leaves Library or names a hidden item.
    nonisolated static func resolveLocal(_ path: String?) -> URL? {
        let root = filesRoot
        let parts = (path ?? "").split(separator: "/").map(String.init)
        guard !parts.contains(where: { $0 == "." || $0 == ".." || $0.hasPrefix(".") }) else { return nil }
        var url = root
        for part in parts { url.appendPathComponent(part) }
        let real = url.resolvingSymlinksInPath().standardizedFileURL
        guard real.path == root.path || real.path.hasPrefix(root.path + "/") else { return nil }
        return real
    }

    /// The "/…" path shown to the PC for a URL inside Library ("/" for Library itself).
    nonisolated static func localPath(_ url: URL) -> String {
        let rel = String(url.path.dropFirst(filesRoot.path.count))
        return rel.isEmpty ? "/" : rel
    }

    /// Folders first, then files, by name; cut short to fit in one record.
    nonisolated static func listLocal(_ folder: URL) throws -> (entries: [DropFSEntry], note: String?) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey]
        let items = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                options: [.skipsHiddenFiles])
        var rows: [DropFSEntry] = []
        for url in items {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isSymbolicLink != true else { continue }
            let isDir = v.isDirectory ?? false
            rows.append(DropFSEntry(n: url.lastPathComponent, d: isDir,
                                    s: isDir ? nil : Int64(v.fileSize ?? 0),
                                    m: v.contentModificationDate.map { Int64($0.timeIntervalSince1970 * 1000) },
                                    p: nil))
        }
        rows.sort { a, b in
            a.isFolder != b.isFolder ? a.isFolder : a.n.localizedStandardCompare(b.n) == .orderedAscending
        }
        var bytes = 0
        var out: [DropFSEntry] = []
        for row in rows {
            bytes += row.n.utf8.count + 60
            if bytes > 240_000 { return (out, "Showing the first \(out.count) of \(rows.count) items.") }
            out.append(row)
        }
        return (out, nil)
    }

    nonisolated private func answerList(_ header: DropWire.Header, over link: DropLink) async throws {
        guard let id = header.id else { return }
        var reply = DropWire.Header()
        reply.id = id
        if let refusal = filesRefusal {
            reply.reason = refusal
            try await link.send(.failed, reply)
            return
        }
        var isDir: ObjCBool = false
        guard let folder = Self.resolveLocal(header.name),
              FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
            reply.reason = "That folder isn't available."
            try await link.send(.failed, reply)
            return
        }
        do {
            let (entries, note) = try Self.listLocal(folder)
            reply.path = Self.localPath(folder)
            reply.entries = entries
            reply.text = note
            try await link.send(.done, reply)
        } catch {
            reply.reason = error.localizedDescription
            try await link.send(.failed, reply)
        }
    }

    nonisolated private func answerFetch(_ header: DropWire.Header, over link: DropLink, from peer: String) async throws {
        guard let id = header.id else { return }
        var reply = DropWire.Header()
        reply.id = id
        var isDir: ObjCBool = false
        if let refusal = filesRefusal {
            reply.reason = refusal
        } else if let url = Self.resolveLocal(header.name), url.path != Self.filesRoot.path,
                  FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
            reply.name = isDir.boolValue ? url.lastPathComponent + ".zip" : url.lastPathComponent
            try await link.send(.done, reply)
            let folder = isDir.boolValue
            // Sent after this reply, on the normal send queue (the read loop keeps reading its ready/done).
            await MainActor.run { self.sendFetched(url, isFolder: folder, to: peer) }
            return
        } else {
            reply.reason = "That file isn't available."
        }
        try await link.send(.failed, reply)
    }

    /// Sends a file the PC asked for; folders are zipped to a temporary .zip first.
    private func sendFetched(_ url: URL, isFolder: Bool, to peer: String) {
        guard let target = connected.first(where: { $0.displayName == peer }) else { return }
        guard isFolder else { send(url, to: [target]); return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("drop-zip-\(UUID().uuidString)", isDirectory: true)
        let zip = dir.appendingPathComponent(url.lastPathComponent + ".zip")
        Task {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try await Task.detached { try LibraryZip.zip(items: [url], to: zip) }.value
                send(zip, to: [target]) { try? FileManager.default.removeItem(at: dir) }
            } catch {
                try? FileManager.default.removeItem(at: dir)
                lastError = "Couldn't zip \(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
    }

    // MARK: Status for PCs (battery, storage…)

    private var statusTask: Task<Void, Never>?
    private var libraryBytes: (value: Int64, at: Date)?

    /// Every minute while something is connected, and whenever the battery changes.
    private func startStatusUpdates() {
        guard statusTask == nil else { return }
        #if os(iOS)
        UIDevice.current.isBatteryMonitoringEnabled = true
        for name in [UIDevice.batteryLevelDidChangeNotification, UIDevice.batteryStateDidChangeNotification,
                     Notification.Name.NSProcessInfoPowerStateDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.pushStatus() }
            }
        }
        #endif
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                await self?.pushStatus()
            }
        }
    }

    /// Sends the status to the given links (default: every connected PC that understands it).
    func pushStatus(to only: [DropLink]? = nil) async {
        let targets = (only ?? Array(links.values)).filter { $0.knows("status") }
        guard !targets.isEmpty else { return }
        var header = DropWire.Header()
        header.phone = await currentStatus()
        for link in targets { try? await link.send(.status, header) }
    }

    private func currentStatus() async -> DropPhoneStatus {
        var s = DropPhoneStatus()
        #if os(iOS)
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        s.model = Self.modelName()
        s.os = "\(device.systemName) \(device.systemVersion)"
        if device.batteryLevel >= 0 { s.battery = Double(device.batteryLevel) }
        s.charging = device.batteryState == .charging || device.batteryState == .full
        #endif
        s.app = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        s.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        s.thermal = switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: nil
        }
        s.uptime = ProcessInfo.processInfo.systemUptime
        #if os(iOS)
        s.call = DropKeepAlive.shared.call
        #endif
        if let v = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
            s.storageFree = v.volumeAvailableCapacityForImportantUsage
            s.storageTotal = v.volumeTotalCapacity.map(Int64.init)
        }
        if let cached = libraryBytes, Date().timeIntervalSince(cached.at) < 600 {
            s.library = cached.value
        } else {
            let bytes = await Task.detached { Self.folderSize(Self.filesRoot) }.value
            libraryBytes = (bytes, Date())
            s.library = bytes
        }
        return s
    }

    nonisolated private static func folderSize(_ folder: URL) -> Int64 {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey],
                                                          options: [.skipsHiddenFiles]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            total += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    #if os(iOS)
    /// "iPhone 15 Pro" for common models; the identifier ("iPhone16,1") otherwise.
    private static func modelName() -> String {
        var info = utsname()
        uname(&info)
        let id = withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        let names = [
            "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13", "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max",
            "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus", "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max",
            "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus", "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
            "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus", "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max",
            "iPhone17,5": "iPhone 16e",
        ]
        return names[id] ?? (id.hasPrefix("x86") || id.hasPrefix("arm64") ? "Simulator" : id)
    }
    #endif

    // MARK: Search from a PC (Spotlight)

    /// Files and folders in Library whose name contains the query. At most 20, at most ~1.5 s.
    nonisolated private func answerSearch(_ header: DropWire.Header, over link: DropLink) async throws {
        guard let id = header.id else { return }
        var reply = DropWire.Header()
        reply.id = id
        if let refusal = filesRefusal {
            reply.reason = refusal
            try await link.send(.failed, reply)
            return
        }
        let query = (header.name ?? "").trimmingCharacters(in: .whitespaces)
        guard query.count >= 2 else {
            reply.entries = []
            try await link.send(.done, reply)
            return
        }
        reply.entries = await Task.detached { Self.searchLocal(query) }.value
        try await link.send(.done, reply)
    }

    nonisolated static func searchLocal(_ query: String) -> [DropFSEntry] {
        let root = filesRoot
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let deadline = Date().addingTimeInterval(1.5)
        var found: [DropFSEntry] = []
        for case let url as URL in walker {
            if found.count >= 20 || Date() > deadline { break }
            guard url.lastPathComponent.localizedStandardContains(query),
                  let v = try? url.resourceValues(forKeys: Set(keys)), v.isSymbolicLink != true else { continue }
            let isDir = v.isDirectory ?? false
            found.append(DropFSEntry(n: url.lastPathComponent, d: isDir, s: isDir ? nil : Int64(v.fileSize ?? 0),
                                     m: v.contentModificationDate.map { Int64($0.timeIntervalSince1970 * 1000) },
                                     p: localPath(url)))
        }
        return found
    }

    // MARK: Progress bookkeeping

    private func update(_ id: UUID, fraction: Double) {
        guard let i = transfers.firstIndex(where: { $0.id == id }) else { return }
        transfers[i].fraction = fraction
    }

    private func finish(_ id: UUID, failure: String?) {
        guard let i = transfers.firstIndex(where: { $0.id == id }) else { return }
        if let failure {
            transfers[i].state = .failed(failure)
        } else {
            transfers[i].fraction = 1
            transfers[i].state = .done
        }
        let t = transfers[i]
        guard !DropNotifier.appIsInFront, !t.name.hasPrefix("PC Screenshot") else { return }
        switch (t.state, t.direction) {
        case (.done, .sending): DropNotifier.post("Sent to \(t.peer)", t.name)
        case (.done, .receiving): DropNotifier.post("Received from \(t.peer)", t.name)
        case (.failed(let reason), _): DropNotifier.post("Transfer failed: \(t.name)", reason)
        default: break
        }
    }

    /// Moves a received temp file into `dir`, never overwriting.
    nonisolated static func store(_ tmp: URL, named raw: String, in dir: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var name = (raw as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "-")
        if name.isEmpty || name == "." || name == ".." { name = "file" }
        var dest = dir.appendingPathComponent(name)
        let ext = dest.pathExtension
        let base = dest.deletingPathExtension().lastPathComponent
        var n = 2
        while fm.fileExists(atPath: dest.path) {
            dest = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        try fm.moveItem(at: tmp, to: dest)
        return dest
    }
}

// MARK: - Shortcut: send the clipboard without opening Grim

#if os(iOS)
/// Shortcuts › "Send Clipboard to PC". Runs in the background, so it works from Back Tap,
/// the Action button or the share sheet. Only paired devices are used.
nonisolated struct SendClipboardToPCIntent: AppIntent {
    static var title: LocalizedStringResource { "Send Clipboard to PC" }
    static var description: IntentDescription {
        IntentDescription("Sends text to your paired PC or Mac running Drop on the same Wi-Fi. Leave Text empty to send the clipboard.")
    }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Text") var text: String?

    static var parameterSummary: some ParameterSummary { Summary("Send \(\.$text) to PC") }

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        var value = text ?? ""
        if value.isEmpty { value = await MainActor.run { UIPasteboard.general.string } ?? "" }
        guard !value.isEmpty else { throw DropError.emptyClipboard }
        let names = try await DropSession.shared.sendClipboardInBackground(value)
        return .result(dialog: "Sent to \(names.joined(separator: ", ")).")
    }
}
#endif

// MARK: - Wake-on-LAN

/// Magic packet: 6 × 0xFF, then the MAC 16 times, sent as UDP broadcast to ports 9 and 7.
/// Note: iOS may block broadcast for apps without the multicast entitlement; the error says so.
enum WakeOnLAN {
    static func packet(_ mac: String) -> Data? {
        let hex = mac.split(whereSeparator: { $0 == ":" || $0 == "-" }).compactMap { UInt8($0, radix: 16) }
        guard hex.count == 6 else { return nil }
        var data = Data(repeating: 0xFF, count: 6)
        for _ in 0..<16 { data.append(contentsOf: hex) }
        return data
    }

    static func send(macs: [String], broadcast: String?) throws {
        let packets = macs.compactMap(packet)
        guard !packets.isEmpty else { throw DropError.wakeFailed("no valid MAC address") }

        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw DropError.wakeFailed(String(cString: strerror(errno))) }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))

        var targets = ["255.255.255.255"]
        if let broadcast, !broadcast.isEmpty, broadcast != targets[0] { targets.insert(broadcast, at: 0) }

        var sent = 0
        var lastError: Int32 = 0
        for host in targets {
            for port: UInt16 in [9, 7] {
                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = port.bigEndian
                guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { continue }
                for data in packets {
                    let n = data.withUnsafeBytes { raw in
                        withUnsafePointer(to: &addr) {
                            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                                sendto(fd, raw.baseAddress, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                            }
                        }
                    }
                    if n == data.count { sent += 1 } else { lastError = errno }
                }
            }
        }
        if sent == 0 {
            let reason = String(cString: strerror(lastError))
            throw DropError.wakeFailed(lastError == EPERM || lastError == EHOSTUNREACH
                ? "\(reason). iOS blocked the broadcast (needs Apple's multicast entitlement)."
                : reason)
        }
    }
}

#if os(iOS)
/// Shortcuts › "Wake PC": sends Wake-on-LAN to the PC Grim knows (first one if several).
nonisolated struct WakePCIntent: AppIntent {
    static var title: LocalizedStringResource { "Wake PC" }
    static var description: IntentDescription {
        IntentDescription("Turns on your PC with Wake-on-LAN. Connect Drop to the PC once while it's on, so Grim learns its address.")
    }
    static var openAppWhenRun: Bool { false }

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let name: String = try await MainActor.run {
            let session = DropSession.shared
            guard let name = session.wakeInfo.keys.sorted().first else { throw DropError.noWakeInfo("your PC") }
            try session.wake(name)
            return name
        }
        return .result(dialog: "Wake signal sent to \(name).")
    }
}

/// Shortcuts › "PC Power": shut down / restart / sleep / lock the paired PC running Drop.
nonisolated struct PCPowerIntent: AppIntent {
    static var title: LocalizedStringResource { "PC Power" }
    static var description: IntentDescription {
        IntentDescription("Shuts down, restarts, sleeps or locks your paired PC. Turn on “Power control” in Drop on the PC first.")
    }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Action") var action: PCPowerAppEnum

    static var parameterSummary: some ParameterSummary { Summary("\(\.$action) PC") }

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let raw = action.rawValue
        guard let a = DropPowerAction(rawValue: raw) else { throw DropError.badFrame }
        let name = try await DropSession.shared.sendPowerInBackground(a)
        return .result(dialog: "\(a.title): sent to \(name).")
    }
}

enum PCPowerAppEnum: String, AppEnum {
    case shutdown, restart, sleep, lock, cancel, speaker, speakerOff
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "PC Action" }
    static var caseDisplayRepresentations: [PCPowerAppEnum: DisplayRepresentation] {
        [.shutdown: "Shut Down", .restart: "Restart", .sleep: "Sleep", .lock: "Lock", .cancel: "Cancel Shutdown",
         .speaker: "Play iPhone Audio on", .speakerOff: "Stop iPhone Audio on"]
    }
}
#endif

// MARK: - Keep running in the background (experimental)

#if os(iOS)

/// Experimental "Keep running in the background": while it's on, Grim plays silence (mixed with other apps' audio, so
/// nothing is interrupted). iOS keeps apps that play audio running, so Mac Drop stays connected to the PC until the
/// switch is turned off or Grim is swiped away. It also watches for phone calls (CallKit only says that a call is
/// ringing, never who is calling) so the PC can show "Incoming call".
@MainActor
final class DropKeepAlive: NSObject, ObservableObject {
    static let shared = DropKeepAlive()

    @Published var enabled: Bool = UserDefaults.standard.bool(forKey: "drop.keepAlive") {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "drop.keepAlive")
            enabled ? start() : stop()
        }
    }
    @Published private(set) var running = false
    /// nil, "ringing" or "active": sent to the PC with the status.
    @Published private(set) var call: String?

    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private let calls = CXCallObserver()

    private override init() {
        super.init()
        calls.setDelegate(self, queue: .main)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(interrupted(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        center.addObserver(self, selector: #selector(reset(_:)), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        center.addObserver(self, selector: #selector(engineChanged(_:)), name: .AVAudioEngineConfigurationChange, object: engine)
    }

    /// Called at launch: resumes if the switch was left on.
    func resumeIfEnabled() { if enabled { start() } }

    /// While the iPhone is the PC's microphone (DropMic.swift) the mic's recording keeps Grim running, and the
    /// silent player must not switch the audio session back to playback.
    private var pausedForMic = false

    func pauseForMic(_ paused: Bool) {
        guard paused != pausedForMic else { return }
        pausedForMic = paused
        if paused { engine.stop(); running = false } else { start() }
    }

    private func start() {
        guard enabled, !pausedForMic, !engine.isRunning else { running = engine.isRunning; return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            if source == nil {
                let format = engine.outputNode.inputFormat(forBus: 0)
                let node = AVAudioSourceNode(format: format) { _, _, _, buffers -> OSStatus in
                    for buffer in UnsafeMutableAudioBufferListPointer(buffers) {
                        if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
                    }
                    return noErr
                }
                engine.attach(node)
                engine.connect(node, to: engine.mainMixerNode, format: format)
                engine.mainMixerNode.outputVolume = 0
                source = node
            }
            try engine.start()
            running = true
        } catch {
            running = false
            DropSession.shared.lastError = "Couldn't keep Grim running in the background: \(error.localizedDescription)"
        }
    }

    private func stop() {
        engine.stop()
        running = false
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    // A call, Siri or another app's audio can pause it; start again afterwards.

    @objc private func interrupted(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        Task { @MainActor in
            if type == .began { self.running = false }
            else { try? await Task.sleep(for: .seconds(1)); self.start() }
        }
    }

    @objc private func reset(_ note: Notification) {
        Task { @MainActor in
            self.engine.stop()
            if let s = self.source { self.engine.detach(s) }
            self.source = nil
            self.running = false
            self.start()
        }
    }

    @objc private func engineChanged(_ note: Notification) {
        Task { @MainActor in if self.enabled && !self.engine.isRunning { self.start() } }
    }
}

extension DropKeepAlive: CXCallObserverDelegate {
    nonisolated func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        let state: String? = call.hasEnded ? nil : call.hasConnected ? "active" : call.isOutgoing ? nil : "ringing"
        Task { @MainActor in
            // Any other ongoing call keeps it "active".
            let others = self.calls.calls.contains { !$0.hasEnded && $0.hasConnected }
            let next = state ?? (others ? "active" : nil)
            guard next != self.call else { return }
            self.call = next
            await DropSession.shared.pushStatus()
        }
    }
}
#endif
