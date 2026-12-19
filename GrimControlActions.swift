//
//  GrimControlActions.swift
//  Grim (app target only)
//
//  The work behind the Control Center buttons (GrimLiveShared.swift). Runs in the app's
//  process, usually in the background, so the result is shown as a notification.
//  The widget extension has its own stub with the same name (GrimWidget/GrimControlActionsStub.swift).
// RS

import Foundation
import UIKit

enum GrimControlActions {

    static func wakePC() async throws {
        do {
            let name: String = try await MainActor.run {
                let session = DropSession.shared
                guard let name = session.wakeInfo.keys.sorted().first else { throw DropError.noWakeInfo("your PC") }
                try session.wake(name)
                return name
            }
            DropNotifier.post("Wake PC", "Wake signal sent to \(name).")
        } catch {
            fail("Wake PC", error)
            throw error
        }
    }

    static func sendClipboard() async throws {
        do {
            let text = await MainActor.run { UIPasteboard.general.string } ?? ""
            guard !text.isEmpty else { throw DropError.emptyClipboard }
            let names = try await DropSession.shared.sendClipboardInBackground(text)
            DropNotifier.post("Clipboard sent", "Sent to \(names.joined(separator: ", ")).")
        } catch {
            fail("Send Clipboard", error)
            throw error
        }
    }

    static func pcPower(_ choice: GrimPCPowerChoice) async throws {
        do {
            guard let action = DropPowerAction(rawValue: choice.rawValue) else { throw DropError.badFrame }
            let name = try await DropSession.shared.sendPowerInBackground(action)
            DropNotifier.post(choice.title, "Sent to \(name).")
        } catch {
            fail(choice.title, error)
            throw error
        }
    }

    private static func fail(_ title: String, _ error: Error) {
        DropNotifier.post(title, error.localizedDescription)
    }
}
