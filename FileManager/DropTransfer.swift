//
//  DropTransfer.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//


//
//  DropSession.swift
//  Shared by the iOS app AND the macOS companion (add to both targets).
//
//  Peer-to-peer file transfer over local Wi-Fi / Bluetooth using MultipeerConnectivity.
//  Both sides advertise and browse; the side with the lower device name sends the invite,
//  the other side asks the user once ("Always Allow" is remembered). Traffic is encrypted.
//
//  Info.plist (both apps):
//    NSLocalNetworkUsageDescription = "Send files between your devices."
//    NSBonjourServices = [ "_rsdrop._tcp", "_rsdrop._udp" ]
//  macOS sandbox: Incoming + Outgoing Network Connections, User Selected File (read/write),
//  Downloads Folder (read/write).
//

import Foundation
import MultipeerConnectivity
#if os(iOS)
import UIKit
#endif

// MARK: - Models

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

/// A pending "device X wants to connect" request.
struct DropInvite: Identifiable, @unchecked Sendable {
    let id = UUID()
    let peer: MCPeerID
    let handler: (Bool, MCSession?) -> Void
}

// MARK: - Session

@MainActor
final class DropSession: NSObject, ObservableObject {
    static let shared = DropSession()
    static let serviceType = "rsdrop"          // 1–15 chars: a–z, 0–9, hyphen

    @Published private(set) var nearby: [MCPeerID] = []
    @Published private(set) var connected: [MCPeerID] = []
    @Published private(set) var connecting: Set<MCPeerID> = []
    @Published private(set) var transfers: [DropTransfer] = []
    @Published private(set) var isRunning = false
    @Published var pendingInvite: DropInvite?
    @Published var lastError: String?

    /// Where received files are saved. Set before `start()`.
    nonisolated(unsafe) var receiveDirectory: URL = FileManager.default.temporaryDirectory
    /// Called on the main actor after a file was saved.
    var onFileReceived: (@MainActor (URL) -> Void)?

    private let myPeer: MCPeerID
    private let session: MCSession
    private let advertiser: MCNearbyServiceAdvertiser
    private let browser: MCNearbyServiceBrowser
    private var observers: [UUID: NSKeyValueObservation] = [:]
    private var receiving: [String: UUID] = [:]
    private let trustKey = "drop.trustedPeers"

    private override init() {
        let name = String(Self.deviceName().prefix(40))
        myPeer = MCPeerID(displayName: name)
        session = MCSession(peer: myPeer, securityIdentity: nil, encryptionPreference: .required)
        advertiser = MCNearbyServiceAdvertiser(peer: myPeer, discoveryInfo: nil, serviceType: Self.serviceType)
        browser = MCNearbyServiceBrowser(peer: myPeer, serviceType: Self.serviceType)
        super.init()
        session.delegate = self
        advertiser.delegate = self
        browser.delegate = self
    }

    private static func deviceName() -> String {
        #if os(iOS)
        return UIDevice.current.name
        #else
        return Host.current().localizedName ?? "Mac"
        #endif
    }

    var deviceName: String { myPeer.displayName }

    // MARK: Lifecycle

    func start() {
        guard !isRunning else { return }
        advertiser.startAdvertisingPeer()
        browser.startBrowsingForPeers()
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        advertiser.stopAdvertisingPeer()
        browser.stopBrowsingForPeers()
        session.disconnect()
        nearby = []
        connected = []
        connecting = []
        isRunning = false
    }

    func invite(_ peer: MCPeerID) {
        guard !connected.contains(peer), !connecting.contains(peer) else { return }
        connecting.insert(peer)
        browser.invitePeer(peer, to: session, withContext: nil, timeout: 20)
    }

    func respond(_ invite: DropInvite, accept: Bool, remember: Bool) {
        if accept && remember { trust(invite.peer) }
        invite.handler(accept, accept ? session : nil)
        pendingInvite = nil
    }

    func clearFinished() { transfers.removeAll { $0.state != .active } }

    private func isTrusted(_ peer: MCPeerID) -> Bool {
        (UserDefaults.standard.stringArray(forKey: trustKey) ?? []).contains(peer.displayName)
    }

    private func trust(_ peer: MCPeerID) {
        var list = UserDefaults.standard.stringArray(forKey: trustKey) ?? []
        if !list.contains(peer.displayName) { list.append(peer.displayName) }
        UserDefaults.standard.set(list, forKey: trustKey)
    }

    // MARK: Sending

    /// Sends one file to every peer in `peers`. `cleanup` runs once all of them finished
    /// (use it to release security-scoped access or delete a temp zip).
    func send(_ url: URL, to peers: [MCPeerID], cleanup: (@MainActor () -> Void)? = nil) {
        guard !peers.isEmpty else { cleanup?(); return }
        var remaining = peers.count
        for peer in peers {
            sendOne(url, to: peer) {
                remaining -= 1
                if remaining == 0 { cleanup?() }
            }
        }
    }

    private func sendOne(_ url: URL, to peer: MCPeerID, done: @escaping @MainActor () -> Void) {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        var t = DropTransfer(id: UUID(), name: url.lastPathComponent, peer: peer.displayName, direction: .sending)

        guard exists, !isDir.boolValue else {
            t.state = .failed(exists ? "Folders can't be sent — zip it first." : "File not found.")
            transfers.insert(t, at: 0)
            done()
            return
        }

        transfers.insert(t, at: 0)
        let id = t.id
        let progress = session.sendResource(at: url, withName: url.lastPathComponent, toPeer: peer) { [weak self] error in
            Task { @MainActor in
                self?.finish(id, error: error)
                done()
            }
        }
        if let progress { watch(progress, id: id) }
    }

    // MARK: Progress bookkeeping

    private func watch(_ progress: Progress, id: UUID) {
        observers[id] = progress.observe(\.fractionCompleted, options: [.initial, .new]) { [weak self] p, _ in
            let f = p.fractionCompleted
            Task { @MainActor in self?.update(id, fraction: f) }
        }
    }

    private func update(_ id: UUID, fraction: Double) {
        guard let i = transfers.firstIndex(where: { $0.id == id }) else { return }
        transfers[i].fraction = fraction
    }

    private func finish(_ id: UUID, error: Error?) {
        observers[id] = nil
        guard let i = transfers.firstIndex(where: { $0.id == id }) else { return }
        if let error {
            transfers[i].state = .failed(error.localizedDescription)
        } else {
            transfers[i].fraction = 1
            transfers[i].state = .done
        }
    }

    // MARK: Receiving

    private func beginReceiving(_ name: String, from peer: MCPeerID, progress: Progress) {
        let t = DropTransfer(id: UUID(), name: name, peer: peer.displayName, direction: .receiving)
        transfers.insert(t, at: 0)
        receiving["\(peer.displayName)|\(name)"] = t.id
        watch(progress, id: t.id)
    }

    private func endReceiving(_ name: String, from peer: MCPeerID, result: Result<URL, Error>) {
        let key = "\(peer.displayName)|\(name)"
        let id: UUID
        if let existing = receiving.removeValue(forKey: key) {
            id = existing
        } else {                                   // tiny file: finished before we saw the start
            let t = DropTransfer(id: UUID(), name: name, peer: peer.displayName, direction: .receiving)
            transfers.insert(t, at: 0)
            id = t.id
        }
        switch result {
        case .success(let url):
            finish(id, error: nil)
            onFileReceived?(url)
        case .failure(let error):
            finish(id, error: error)
        }
    }

    /// Moves the temp file MultipeerConnectivity hands us into `dir`, never overwriting.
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

// MARK: - MCSessionDelegate

extension DropSession: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in
            switch state {
            case .connected:
                connecting.remove(peerID)
                if !connected.contains(peerID) { connected.append(peerID) }
            case .connecting:
                connecting.insert(peerID)
            case .notConnected:
                connecting.remove(peerID)
                connected.removeAll { $0 == peerID }
            @unknown default:
                break
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {}

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}

    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String,
                             fromPeer peerID: MCPeerID, with progress: Progress) {
        Task { @MainActor in beginReceiving(resourceName, from: peerID, progress: progress) }
    }

    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String,
                             fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {
        // The temp file disappears when this method returns, so move it right here.
        let result: Result<URL, Error>
        if let error {
            result = .failure(error)
        } else if let localURL {
            let dir = receiveDirectory
            result = Result { try Self.store(localURL, named: resourceName, in: dir) }
        } else {
            result = .failure(CocoaError(.fileReadUnknown))
        }
        Task { @MainActor in endReceiving(resourceName, from: peerID, result: result) }
    }
}

// MARK: - Advertiser / Browser

extension DropSession: MCNearbyServiceAdvertiserDelegate {
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
                                withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        let invite = DropInvite(peer: peerID, handler: invitationHandler)
        Task { @MainActor in
            if isTrusted(peerID) { invite.handler(true, session) } else { pendingInvite = invite }
        }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in lastError = message }
    }
}

extension DropSession: MCNearbyServiceBrowserDelegate {
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        Task { @MainActor in
            if !nearby.contains(peerID) { nearby.append(peerID) }
            if myPeer.displayName < peerID.displayName { invite(peerID) }   // only one side auto-invites
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor in nearby.removeAll { $0 == peerID } }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in lastError = message }
    }
}
