//
//  PCRemote.swift
//  Menu tab: Remote Control (your PC's screen inside Grim).
//
//  The PCs this iPhone knows, how they're reached, and what is asked of Grim on them.
//    • Grim for Windows (alsh3la/GrimDrop, page "Remote") runs TailRemote, which shows the PC on a web page.
//      PCRemoteScreen.swift shows that page full screen, with buttons of its own.
//    • A paired PC on the same Wi-Fi tells its address by itself, and can be asked to turn remote control on or off
//      (Drop message "remote", DropSession.Remote.cs on the PC). A PC can also be added with its code or address.
//    • Two ways in: Tailscale (https://….ts.net:7443, from anywhere) and home Wi-Fi (http://192.168.…:7444, with a code).
//      The home code gives access to the PC, so it's kept in the Keychain.
//

import LocalAuthentication
import SwiftUI

// MARK: - A PC

struct PCRemotePC: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// "https://pc.tail1.ts.net:7443", or empty.
    var away = ""
    /// "http://192.168.1.20:7444" without its code, or empty.
    var home = ""
    /// The PC's name in Drop, once it told its address by itself.
    var drop: String?
    var opened: Date?

    fileprivate var codeKey: String { "pcremote.\(id.uuidString)" }
}

/// An address from a code, the clipboard or the keyboard.
struct PCRemoteAddress: Equatable {
    enum Way { case away, home }
    let way: Way
    /// Scheme, host and port.
    let base: String
    /// What comes after it: "/T/7KQ2MX" signs in with the PC's code. Empty when there is none.
    let entry: String

    init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if !text.contains("://") {
            let host = text.split(whereSeparator: { ":/".contains($0) }).first.map(String.init) ?? ""
            text = (host.lowercased().hasSuffix(".ts.net") ? "https://" : "http://") + text
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        switch scheme {
        case "https": way = .away
        case "http" where Self.isLocal(host): way = .home
        default: return nil
        }
        base = "\(scheme)://\(host):\(url.port ?? (way == .away ? 7443 : 7444))"
        entry = way == .home && url.path.lowercased().hasPrefix("/t/") ? url.path : ""
    }

    /// Without encryption only inside the home network (or a private VPN).
    private static func isLocal(_ host: String) -> Bool {
        if host.hasSuffix(".local") || !host.contains(".") { return host != "localhost" }
        let p = host.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1]))
            || (p[0] == 100 && (64...127).contains(p[1])) || (p[0] == 169 && p[1] == 254)
    }

    var host: String { URL(string: base)?.host ?? base }
}

/// What Grim on the PC answers (RemoteRules.ForPhone).
struct PCRemoteState: Decodable, Equatable {
    var installed = false
    var on = false
    var busy = false
    /// "Reach the locked PC": only the PC can turn it off.
    var service = false
    var address = ""
    var wifi = ""
    var note = ""
    var error = ""
}

// MARK: - Options

/// The keys of the choices on the Remote Control page.
enum PCRemoteOption {
    static let way = "pcremote.way"
    static let autoOn = "pcremote.autoOn"
    static let autoOff = "pcremote.autoOff"
    static let lock = "pcremote.lock"
    static let landscape = "pcremote.landscape"
    static let awake = "pcremote.awake"
    static let touch = "pcremote.touch"
    static let sound = "pcremote.sound"
    static let saver = "pcremote.saver"
    static let hud = "pcremote.hud"
    static let leftHand = "pcremote.leftHand"
    static let buttons = "pcremote.buttons"

    static func isOn(_ key: String, default value: Bool) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? value }
}

enum PCRemoteWay: String, CaseIterable, Identifiable {
    case tailscale, home, onlyTailscale
    var id: String { rawValue }
    var title: String {
        switch self {
        case .tailscale: return "Tailscale first"
        case .home: return "Home Wi-Fi first"
        case .onlyTailscale: return "Only Tailscale"
        }
    }
}

// MARK: - Shortcut buttons

struct PCRemoteButton: Identifiable, Equatable {
    enum Action: Equatable { case keys([String]), copy, paste }
    let id: String
    let title: String
    let icon: String
    let action: Action

    static let all: [PCRemoteButton] = [
        .init(id: "start", title: "Start", icon: "square.grid.2x2", action: .keys(["MetaLeft"])),
        .init(id: "windows", title: "All windows", icon: "rectangle.3.group", action: .keys(["MetaLeft", "Tab"])),
        .init(id: "switch", title: "Last window", icon: "arrow.left.arrow.right", action: .keys(["AltLeft", "Tab"])),
        .init(id: "desktop", title: "Desktop", icon: "menubar.dock.rectangle", action: .keys(["MetaLeft", "KeyD"])),
        .init(id: "copy", title: "Copy to iPhone", icon: "doc.on.doc", action: .copy),
        .init(id: "paste", title: "Paste from iPhone", icon: "doc.on.clipboard", action: .paste),
        .init(id: "explorer", title: "Files", icon: "folder", action: .keys(["MetaLeft", "KeyE"])),
        .init(id: "search", title: "Search", icon: "magnifyingglass", action: .keys(["MetaLeft", "KeyS"])),
        .init(id: "closeWindow", title: "Close window", icon: "xmark.square", action: .keys(["AltLeft", "F4"])),
        .init(id: "taskManager", title: "Task Manager", icon: "chart.bar", action: .keys(["ControlLeft", "ShiftLeft", "Escape"])),
        .init(id: "undo", title: "Undo", icon: "arrow.uturn.backward", action: .keys(["ControlLeft", "KeyZ"])),
        .init(id: "escape", title: "Esc", icon: "escape", action: .keys(["Escape"])),
        .init(id: "enter", title: "Enter", icon: "return", action: .keys(["Enter"])),
        .init(id: "selectAll", title: "Select all", icon: "selection.pin.in.out", action: .keys(["ControlLeft", "KeyA"])),
        .init(id: "refresh", title: "Refresh", icon: "arrow.clockwise", action: .keys(["F5"])),
        .init(id: "fullScreen", title: "Full screen (F11)", icon: "arrow.up.left.and.arrow.down.right", action: .keys(["F11"])),
        .init(id: "playPause", title: "Play or pause", icon: "playpause", action: .keys(["MediaPlayPause"])),
        .init(id: "louder", title: "Louder", icon: "speaker.plus", action: .keys(["AudioVolumeUp"])),
        .init(id: "quieter", title: "Quieter", icon: "speaker.minus", action: .keys(["AudioVolumeDown"])),
        .init(id: "settings", title: "Windows Settings", icon: "gearshape", action: .keys(["MetaLeft", "KeyI"])),
        .init(id: "snip", title: "Cut out a picture", icon: "scissors", action: .keys(["MetaLeft", "ShiftLeft", "KeyS"])),
        .init(id: "desktopLeft", title: "Desktop to the left", icon: "arrow.left.square", action: .keys(["ControlLeft", "MetaLeft", "ArrowLeft"])),
        .init(id: "desktopRight", title: "Desktop to the right", icon: "arrow.right.square", action: .keys(["ControlLeft", "MetaLeft", "ArrowRight"])),
        .init(id: "secure", title: "Ctrl Alt Del", icon: "lock.shield", action: .keys(["ControlLeft", "AltLeft", "Delete"])),
    ]

    static let standard = "start,windows,switch,desktop,copy,paste,explorer,closeWindow,taskManager"

    static func chosen(_ raw: String) -> [PCRemoteButton] {
        raw.split(separator: ",").compactMap { id in all.first { $0.id == id } }
    }
}

// MARK: - Model

struct PCRemoteVisit: Identifiable {
    let id = UUID()
    let pc: PCRemotePC
    let url: URL
    let way: PCRemoteAddress.Way
    /// This visit turned remote control on, so it may turn it off again.
    let turnedOn: Bool
}

enum PCRemoteError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let text) = self { return text }
        return nil
    }
}

@MainActor
final class PCRemote: ObservableObject {
    static let shared = PCRemote()

    enum Reach { case looking, away, home, none }

    @Published private(set) var pcs: [PCRemotePC] = []
    /// What a connected PC said last, by its name in Drop.
    @Published private(set) var states: [String: PCRemoteState] = [:]
    /// Why a connected PC doesn't answer, by its name in Drop.
    @Published private(set) var refusals: [String: String] = [:]
    @Published private(set) var reach: [UUID: Reach] = [:]
    /// The PC that is being opened or turned on or off.
    @Published private(set) var busy: UUID?
    @Published private(set) var busyText = ""
    @Published var problem: String?
    @Published var visit: PCRemoteVisit?

    private let key = "pcremote.pcs"
    private var drop: DropSession { .shared }
    private var probed = Date.distantPast
    nonisolated private static let web: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    private init() {
        pcs = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([PCRemotePC].self, from: $0) } ?? []
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(pcs), forKey: key)
    }

    private func change(_ id: UUID, _ edit: (inout PCRemotePC) -> Void) {
        guard let i = pcs.firstIndex(where: { $0.id == id }) else { return }
        var pc = pcs[i]
        edit(&pc)
        guard pc != pcs[i] else { return }
        pcs[i] = pc
        save()
    }

    // MARK: The list

    /// Adds an address, or gives it to the PC that already has it.
    @discardableResult
    func add(_ text: String) -> Bool {
        guard let address = PCRemoteAddress(text) else { return false }
        let known = pcs.first { address.way == .away ? $0.away == address.base : $0.home == address.base }
        let pc = known ?? PCRemotePC(name: address.way == .away ? String(address.host.split(separator: ".").first ?? "PC").uppercased() : "My PC")
        if known == nil { pcs.append(pc) }
        put(address, on: pc.id)
        save()
        Task { await probe() }
        return true
    }

    private func put(_ address: PCRemoteAddress, on id: UUID) {
        change(id) { if address.way == .away { $0.away = address.base } else { $0.home = address.base } }
        if address.way == .home, !address.entry.isEmpty, let pc = pcs.first(where: { $0.id == id }),
           SecretStore.getString(pc.codeKey) != address.entry {
            SecretStore.setString(address.entry, for: pc.codeKey)
        }
    }

    func rename(_ pc: PCRemotePC, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { change(pc.id) { $0.name = name } }
    }

    func forget(_ pc: PCRemotePC) {
        SecretStore.remove(pc.codeKey)
        pcs.removeAll { $0.id == pc.id }
        reach[pc.id] = nil
        save()
    }

    // MARK: Asking Grim on the PC

    /// Connected and paired PCs whose Grim knows about this.
    var askable: [String] { drop.connected.map(\.displayName).filter { drop.knows("remote", on: $0) } }

    /// Connected PCs whose Grim is too old.
    var outdated: [String] { drop.connected.map(\.displayName).filter { drop.isPC($0) && !drop.knows("remote", on: $0) } }

    func state(of pc: PCRemotePC) -> PCRemoteState? { pc.drop.flatMap { askable.contains($0) ? states[$0] : nil } }

    @discardableResult
    private func ask(_ wish: String, _ name: String) async throws -> PCRemoteState {
        do {
            let answer = try await drop.remote(wish, on: name)
            guard let state = try? PCRemoteState(json: answer) else { throw PCRemoteError.message("\(name) gave an answer Grim can't read. Update Grim on both.") }
            refusals[name] = nil
            if states[name] != state { states[name] = state }
            take(state, from: name)
            return state
        } catch {
            if wish == "state" { refusals[name] = error.localizedDescription; states[name] = nil }
            throw error
        }
    }

    /// Keeps the addresses a paired PC tells, so it's found from anywhere later.
    private func take(_ state: PCRemoteState, from name: String) {
        let addresses = [state.address, state.wifi].compactMap(PCRemoteAddress.init)
        guard !addresses.isEmpty else { return }
        let id: UUID
        if let known = pcs.first(where: { pc in
            pc.drop == name || (pc.drop == nil && addresses.contains { $0.base == pc.away || $0.base == pc.home })
        }) {
            id = known.id
            change(id) { $0.drop = name }
        } else {
            let pc = PCRemotePC(name: name, drop: name)
            id = pc.id
            pcs.append(pc)
            save()
        }
        for address in addresses { put(address, on: id) }
    }

    /// Runs while the page shows.
    func follow() async {
        while !Task.isCancelled {
            for name in askable where busy == nil { _ = try? await ask("state", name) }
            for name in states.keys where !drop.isConnected(name) { states[name] = nil }
            for name in refusals.keys where !drop.isConnected(name) { refusals[name] = nil }
            if Date().timeIntervalSince(probed) > 20, busy == nil { await probe() }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    /// Asks Grim to turn it on or off and waits until it is.
    private func turn(_ on: Bool, _ name: String) async throws {
        var state = try await ask(on ? "on" : "off", name)
        let started = Date()
        // Right after turning on, the address can take a moment.
        while state.on != on || state.busy || (on && state.address.isEmpty && state.wifi.isEmpty) {
            if !state.busy {
                if !state.error.isEmpty { throw PCRemoteError.message(state.error) }
                if on, state.on, !state.note.isEmpty, Date().timeIntervalSince(started) > 8 { throw PCRemoteError.message(state.note) }
            }
            guard Date().timeIntervalSince(started) < 45 else {
                throw PCRemoteError.message(on ? "It didn't turn on in time. Windows may be asking something on the PC." : "It didn't turn off in time.")
            }
            try await Task.sleep(for: .seconds(1))
            state = try await ask("state", name)
        }
    }

    func turn(_ on: Bool, _ pc: PCRemotePC) async {
        guard busy == nil, let name = pc.drop else { return }
        busy = pc.id
        busyText = on ? "Turning on…" : "Turning off…"
        problem = nil
        defer { busy = nil }
        do { try await turn(on, name) } catch { problem = error.localizedDescription }
        await probe()
    }

    /// Turns on a paired PC that isn't in the list yet; its address then puts it there.
    func turnOnNew(_ name: String) async {
        guard busy == nil else { return }
        busy = UUID()
        busyText = "Turning on…"
        problem = nil
        defer { busy = nil }
        do { try await turn(true, name) } catch { problem = error.localizedDescription }
    }

    // MARK: Finding the way in

    /// Something answers there as TailRemote does: its status, or "sign in first".
    nonisolated private static func answers(_ base: String, within seconds: Double) async -> Bool {
        guard !base.isEmpty, let url = URL(string: base + "/api/status") else { return false }
        let request = URLRequest(url: url, timeoutInterval: seconds)
        guard let (data, response) = try? await web.data(for: request), let http = response as? HTTPURLResponse,
              http.statusCode == 200 || http.statusCode == 401,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return json["displays"] != nil || json["authRequired"] != nil
    }

    private func probe() async {
        probed = Date()
        for pc in pcs {
            if reach[pc.id] == nil { reach[pc.id] = .looking }
            async let away = Self.answers(pc.away, within: 5)
            async let home = Self.answers(pc.home, within: 3)
            let (a, h) = await (away, home)
            let next: Reach = a ? .away : h ? .home : .none
            if reach[pc.id] != next { reach[pc.id] = next }
        }
    }

    private func route(_ pc: PCRemotePC) async -> (URL, PCRemoteAddress.Way)? {
        let order: [PCRemoteAddress.Way]
        switch PCRemoteWay(rawValue: UserDefaults.standard.string(forKey: PCRemoteOption.way) ?? "") ?? .tailscale {
        case .tailscale: order = [.away, .home]
        case .home: order = [.home, .away]
        case .onlyTailscale: order = [.away]
        }
        for way in order {
            let base = way == .away ? pc.away : pc.home
            guard await Self.answers(base, within: way == .away ? 6 : 3) else { continue }
            let entry = way == .home ? SecretStore.getString(pc.codeKey) ?? "" : ""
            if let url = URL(string: base + (entry.isEmpty ? "/" : entry)) { return (url, way) }
        }
        return nil
    }

    // MARK: Opening

    func openLast() async {
        guard let pc = pcs.max(by: { ($0.opened ?? .distantPast) < ($1.opened ?? .distantPast) }) else { return }
        await open(pc)
    }

    func open(_ pc: PCRemotePC) async {
        guard busy == nil, visit == nil else { return }
        busy = pc.id
        busyText = "Connecting…"
        problem = nil
        defer { busy = nil }
        do {
            if PCRemoteOption.isOn(PCRemoteOption.lock, default: false) { try await unlock(pc.name) }
            var turnedOn = false
            if let name = pc.drop, askable.contains(name) {
                let state = try? await ask("state", name)          // also brings a new home code
                if let state, !state.on, PCRemoteOption.isOn(PCRemoteOption.autoOn, default: true) {
                    busyText = "Turning on…"
                    try await turn(true, name)
                    turnedOn = true
                    busyText = "Connecting…"
                }
            }
            guard let fresh = pcs.first(where: { $0.id == pc.id }) else { return }
            guard let (url, way) = await route(fresh) else { throw PCRemoteError.message(whyNot(fresh)) }
            change(pc.id) { $0.opened = Date() }
            visit = PCRemoteVisit(pc: fresh, url: url, way: way, turnedOn: turnedOn)
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }

    private func whyNot(_ pc: PCRemotePC) -> String {
        if let state = state(of: pc), !state.on { return "Remote control is off on \(pc.name). Turn it on here or on the PC." }
        if pc.away.isEmpty { return "\(pc.name) doesn't answer on this Wi-Fi. Away from home it needs Tailscale on the PC and the iPhone." }
        return "\(pc.name) doesn't answer. Check that it's awake, that remote control is on in Grim, and that Tailscale is connected on this iPhone."
    }

    private func unlock(_ name: String) async throws {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            throw PCRemoteError.message("Set a passcode on this iPhone first, or turn off “Ask for Face ID”.")
        }
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Control \(name)") else { throw CancellationError() }
        } catch { throw CancellationError() }
    }

    /// The PC's screen was closed.
    func left(_ visit: PCRemoteVisit) {
        self.visit = nil
        probed = .distantPast
        guard visit.turnedOn, PCRemoteOption.isOn(PCRemoteOption.autoOff, default: false),
              let name = visit.pc.drop, askable.contains(name) else { return }
        Task { _ = try? await ask("off", name) }
    }

    // MARK: Waking

    func canWake(_ pc: PCRemotePC) -> Bool { pc.drop.map { drop.wakeInfo[$0] != nil } ?? false }

    func wake(_ pc: PCRemotePC) {
        guard let name = pc.drop else { return }
        do {
            try drop.wake(name)
            problem = nil
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch { problem = error.localizedDescription }
    }
}

extension PCRemoteState {
    private enum Keys: String, CodingKey { case installed, on, busy, service, address, wifi, note, error }

    /// A field the PC doesn't send keeps its default, so either side can be newer.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        installed = (try? c.decode(Bool.self, forKey: .installed)) ?? false
        on = (try? c.decode(Bool.self, forKey: .on)) ?? false
        busy = (try? c.decode(Bool.self, forKey: .busy)) ?? false
        service = (try? c.decode(Bool.self, forKey: .service)) ?? false
        address = (try? c.decode(String.self, forKey: .address)) ?? ""
        wifi = (try? c.decode(String.self, forKey: .wifi)) ?? ""
        note = (try? c.decode(String.self, forKey: .note)) ?? ""
        error = (try? c.decode(String.self, forKey: .error)) ?? ""
    }

    init(json: String) throws { self = try JSONDecoder().decode(PCRemoteState.self, from: Data(json.utf8)) }
}
