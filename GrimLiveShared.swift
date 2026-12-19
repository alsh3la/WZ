//
//  GrimLiveShared.swift
//  Grim + GrimWidgetExtension (add to BOTH targets)
//
//  Types the app and the widget extension must agree on:
//   • GrimTransferAttributes: the Live Activity / Dynamic Island for Drop transfers and downloads.
//     The app starts and updates it (GrimLiveActivityCenter.swift); the extension draws it
//     (GrimWidget/GrimTransferLiveActivity.swift).
//   • The Control Center actions (iOS 18+): the controls live in the extension
//     (GrimWidget/GrimControls.swift), but the work needs Drop, which lives in the app.
//     LiveActivityIntent makes iOS run `perform` in the app's process (in the background),
//     where GrimControlActions (GrimControlActions.swift) does the real work. The extension's
//     copy of GrimControlActions is a stub that is never called.
// RS

import Foundation
import ActivityKit
import AppIntents

// MARK: - Live Activity

struct GrimTransferAttributes: ActivityAttributes {
    enum Source: String, Codable, Hashable { case drop, download }
    enum Phase: String, Codable, Hashable { case active, done, failed }

    struct ContentState: Codable, Hashable {
        /// File in progress (or the result line once finished).
        var title: String
        /// "to Reims-PC", "from Mac · 2 more", "3 files"…
        var detail: String
        /// 0…1, average of the active items.
        var fraction: Double
        var activeCount: Int
        var phase: Phase
        /// Drop only: true = this iPhone is sending.
        var sending: Bool
    }

    var source: Source
}

extension GrimTransferAttributes.Source {
    var label: String { self == .drop ? "Drop" : "Downloads" }
}

// MARK: - Control Center actions

/// PC power choices offered by the "PC Power" control.
enum GrimPCPowerChoice: String, AppEnum {
    case lock, sleep, restart, shutdown

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "PC Action" }
    static var caseDisplayRepresentations: [GrimPCPowerChoice: DisplayRepresentation] {
        [.lock: "Lock", .sleep: "Sleep", .restart: "Restart", .shutdown: "Shut Down"]
    }

    var title: String {
        switch self {
        case .lock: "Lock PC"
        case .sleep: "Sleep PC"
        case .restart: "Restart PC"
        case .shutdown: "Shut Down PC"
        }
    }

    var symbol: String {
        switch self {
        case .lock: "lock.fill"
        case .sleep: "moon.fill"
        case .restart: "arrow.clockwise"
        case .shutdown: "power"
        }
    }
}

/// Control Center › Wake PC. Hidden from Shortcuts (it already has "Wake PC").
struct GrimWakePCControlIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Wake PC" }
    static var description: IntentDescription { IntentDescription("Turns on your PC with Wake-on-LAN.") }
    static var isDiscoverable: Bool { false }

    init() {}

    func perform() async throws -> some IntentResult {
        try await GrimControlActions.wakePC()
        return .result()
    }
}

/// Control Center › Send Clipboard to PC. Hidden from Shortcuts (it already has one).
struct GrimSendClipboardControlIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Send Clipboard to PC" }
    static var description: IntentDescription { IntentDescription("Sends the clipboard text to your paired PC or Mac.") }
    static var isDiscoverable: Bool { false }

    init() {}

    func perform() async throws -> some IntentResult {
        try await GrimControlActions.sendClipboard()
        return .result()
    }
}

/// Control Center › PC Power (the action is picked when the control is added).
struct GrimPCPowerControlIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "PC Power" }
    static var description: IntentDescription { IntentDescription("Locks, sleeps, restarts or shuts down your paired PC.") }
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Action", default: .lock) var action: GrimPCPowerChoice

    init() {}
    init(action: GrimPCPowerChoice) { self.action = action }

    func perform() async throws -> some IntentResult {
        try await GrimControlActions.pcPower(action)
        return .result()
    }
}
