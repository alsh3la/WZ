//
//  GrimControlActionsStub.swift
//  GrimWidgetExtension only
//
//  The control intents in GrimLiveShared.swift are LiveActivityIntents, so iOS runs them in
//  the app's process, where the real GrimControlActions (GrimControlActions.swift) lives.
//  This copy only lets the shared file compile in the extension; it is never called.
// RS

import Foundation

enum GrimControlActions {
    struct NeedsApp: LocalizedError {
        var errorDescription: String? { "Open Grim once, then try again." }
    }

    static func wakePC() async throws { throw NeedsApp() }
    static func sendClipboard() async throws { throw NeedsApp() }
    static func pcPower(_ choice: GrimPCPowerChoice) async throws { throw NeedsApp() }
}
