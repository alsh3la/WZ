//
//  SyncTask.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//


// RScodSyncTask.swift  —  iOS RScod project
// Requires entitlements:  com.apple.security.network.server (not needed client-only)
//                         com.apple.security.network.client

import Foundation
import Network
import UIKit
import Darwin

// ============================================================
// MARK: Wire Types
// ============================================================

struct SyncTask: Codable {
    var id:        UUID
    var title:     String
    var priority:  String
    var value:     String
    var completed: Bool
    var timestamp: Date
    var category:  String
    // NEW — tells the Mac to remove this task from its store.
    // Default = false keeps backward wire-compat with older Mac builds.
    var isDeleted: Bool = false
}

struct SyncMessage: Codable {
    var deviceName: String
    var tasks:      [SyncTask]
}

// ============================================================
// MARK: TaskSyncClient  (Thread-Safe)
// ============================================================

final class TaskSyncClient {

    var onReceiveTasks:     (([SyncTask]) -> Void)?
    var onConnectionChange: ((Bool)       -> Void)?

    private(set) var isConnected = false {
        didSet {
            guard oldValue != isConnected else { return }
            DispatchQueue.main.async { [weak self] in
                self?.onConnectionChange?(self?.isConnected ?? false)
            }
        }
    }
    private(set) var lastSyncDate: Date? = nil

    private let stateLock = NSLock()
    private var connection: NWConnection?
    private var recvBuf    = Data()
    private var shouldBeRunning = false

    private let queue    = DispatchQueue(label: "rs.cod.sync",       qos: .utility)
    private let udpQueue = DispatchQueue(label: "rs.cod.discovery",  qos: .userInitiated)

    private var udpSock: Int32 = -1
    private var udpSrc:  DispatchSourceRead?
    private var retryWorkItem: DispatchWorkItem?

    static let tcpPort:       UInt16 = 57432
    static let discoveryPort: UInt16 = 57431

    deinit { stop() }

    // MARK: – Public API

    func start() {
        stateLock.lock()
        guard !shouldBeRunning else { stateLock.unlock(); return }
        shouldBeRunning = true
        stateLock.unlock()
        stopDiscovery()
        startDiscovery()
    }

    func stop() {
        stateLock.lock()
        shouldBeRunning = false
        let conn = connection
        connection = nil
        recvBuf.removeAll()
        stateLock.unlock()

        conn?.cancel()
        stopDiscovery()
        cancelRetry()

        DispatchQueue.main.async { [weak self] in self?.isConnected = false }
    }

    /// Push all tasks (full sync payload).
    func pushTasks(_ tasks: [SyncTask]) {
        stateLock.lock()
        guard let conn = connection, conn.state == .ready else {
            stateLock.unlock(); return
        }
        stateLock.unlock()
        let msg = SyncMessage(deviceName: UIDevice.current.name, tasks: tasks)
        send(msg, to: conn)
    }

    /// Push a single task change (toggle complete, or deletion with isDeleted=true).
    func pushSingleTask(_ task: SyncTask) {
        stateLock.lock()
        guard let conn = connection, conn.state == .ready else {
            stateLock.unlock(); return
        }
        stateLock.unlock()
        let msg = SyncMessage(deviceName: UIDevice.current.name, tasks: [task])
        send(msg, to: conn)
    }

    // MARK: – UDP Discovery

    private func startDiscovery() {
        udpSock = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard udpSock != -1 else {
            print("[TaskSyncClient] UDP socket failed")
            scheduleRetry(); return
        }

        var yes: Int32 = 1
        setsockopt(udpSock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(udpSock, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr        = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port   = Self.discoveryPort.bigEndian
        addr.sin_addr   = in_addr(s_addr: INADDR_ANY)

        let bindOK = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(udpSock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        } == 0

        guard bindOK else {
            print("[TaskSyncClient] UDP bind failed")
            Darwin.close(udpSock); udpSock = -1
            scheduleRetry(); return
        }

        udpSrc = DispatchSource.makeReadSource(fileDescriptor: udpSock, queue: udpQueue)
        udpSrc?.setEventHandler { [weak self] in self?.udpReadable() }
        udpSrc?.setCancelHandler { [weak self] in
            guard let self, self.udpSock != -1 else { return }
            Darwin.close(self.udpSock)
            self.udpSock = -1
        }
        udpSrc?.resume()
        print("[TaskSyncClient] 👂 Listening for Mac beacon on UDP :\(Self.discoveryPort)")
    }

    private func stopDiscovery() {
        udpSrc?.cancel(); udpSrc = nil
        if udpSock != -1 {
            Darwin.shutdown(udpSock, SHUT_RDWR)
            Darwin.close(udpSock)
            udpSock = -1
        }
    }

    private func cancelRetry() {
        retryWorkItem?.cancel(); retryWorkItem = nil
    }

    private func udpReadable() {
        var buf    = [UInt8](repeating: 0, count: 1024)
        var sender = sockaddr_storage()
        var slen   = socklen_t(MemoryLayout<sockaddr_storage>.size)

        let n = withUnsafeMutablePointer(to: &sender) { senderPtr in
            senderPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { addrPtr in
                buf.withUnsafeMutableBufferPointer { bufPtr in
                    guard let base = bufPtr.baseAddress else { return ssize_t(-1) }
                    return Darwin.recvfrom(udpSock, base, bufPtr.count, 0, addrPtr, &slen)
                }
            }
        }
        guard n > 0 else { return }

        guard let msg = String(bytes: buf[..<Int(n)], encoding: .utf8),
              msg.hasPrefix("RSTASK|") else { return }

        var ipCStr = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        withUnsafeMutablePointer(to: &sender) { storagePtr in
            storagePtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sinPtr in
                withUnsafeMutablePointer(to: &sinPtr.pointee.sin_addr) { addrPtr in
                    inet_ntop(AF_INET, addrPtr, &ipCStr, socklen_t(INET_ADDRSTRLEN))
                }
            }
        }
        let ip = String(cString: ipCStr)
        print("[TaskSyncClient] 📡 Beacon from \(ip)")

        stateLock.lock()
        let shouldConnect = (connection == nil && shouldBeRunning)
        stateLock.unlock()
        guard shouldConnect else { return }

        queue.async { [weak self] in self?.connect(to: ip) }
    }

    // MARK: – TCP Connection

    private func connect(to ip: String) {
        guard let port = NWEndpoint.Port(rawValue: Self.tcpPort) else {
            print("[TaskSyncClient] Invalid port"); scheduleRetry(); return
        }

        let conn = NWConnection(host: NWEndpoint.Host(ip), port: port, using: .tcp)

        stateLock.lock()
        guard shouldBeRunning else { stateLock.unlock(); conn.cancel(); return }
        connection = conn
        stateLock.unlock()

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                print("[TaskSyncClient] ✅ Connected → \(ip)")
                self.isConnected = true
                self.startReceiving(conn)

            case .failed(let err):
                print("[TaskSyncClient] ❌ \(ip):", err)
                fallthrough
            case .cancelled:
                self.stateLock.lock()
                if self.connection === conn {
                    self.connection = nil
                    self.recvBuf.removeAll()
                }
                self.stateLock.unlock()
                self.isConnected = false
                self.scheduleRetry()

            default: break
            }
        }
        conn.start(queue: queue)
    }

    private func scheduleRetry() {
        cancelRetry()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let running = self.shouldBeRunning
            let hasConn = self.connection != nil
            self.stateLock.unlock()
            guard running && !hasConn else { return }
            self.stopDiscovery()
            self.startDiscovery()
        }
        retryWorkItem = item
        udpQueue.asyncAfter(deadline: .now() + 4, execute: item)
    }

    // MARK: – Framing (4-byte length prefix + JSON)

    private func send(_ msg: SyncMessage, to conn: NWConnection) {
        guard let body = try? JSONEncoder().encode(msg) else { return }
        var length = UInt32(body.count).bigEndian
        let frame  = Data(bytes: &length, count: 4) + body
        conn.send(content: frame, completion: .contentProcessed { [weak self] error in
            if let error {
                print("[TaskSyncClient] Send error:", error)
                self?.connection?.cancel()
            }
        })
    }

    private func startReceiving(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
            [weak self, weak conn] data, _, isComplete, error in
            guard let self, let conn else { return }

            if let data, !data.isEmpty {
                self.stateLock.lock()
                self.recvBuf.append(data)
                let buf = self.recvBuf
                self.stateLock.unlock()
                self.processFrames(buffer: buf)
            }

            if error != nil || isComplete { conn.cancel(); return }
            self.startReceiving(conn)
        }
    }

    private func processFrames(buffer: Data) {
        var work = buffer

        while work.count >= 4 {
            let len = Int(work.prefix(4).withUnsafeBytes { UInt32(bigEndian: $0.load(as: UInt32.self)) })
            guard len > 0, work.count >= 4 + len else { break }

            let payload = work.subdata(in: 4..<4 + len)
            work = work.subdata(in: 4 + len..<work.count)

            guard let msg = try? JSONDecoder().decode(SyncMessage.self, from: payload) else { continue }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.lastSyncDate = Date()
                self.onReceiveTasks?(msg.tasks)
            }
        }

        stateLock.lock()
        recvBuf = work
        stateLock.unlock()
    }
}
