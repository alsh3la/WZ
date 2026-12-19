//
//  GrimControls.swift
//  GrimWidgetExtension
//
//  Control Center / Lock Screen / Action button controls (iOS 18+):
//   • Wake PC              — Wake-on-LAN to the PC Grim knows
//   • Send Clipboard to PC — clipboard text to the paired PC/Mac
//   • PC Power             — Lock / Sleep / Restart / Shut Down (picked when the control is added)
//  The intents (GrimLiveShared.swift) run in the app's process, which owns Drop.
// RS

import WidgetKit
import SwiftUI
import AppIntents

struct GrimWakePCControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "GrimWakePCControl") {
            ControlWidgetButton(action: GrimWakePCControlIntent()) {
                Label("Wake PC", systemImage: "power.circle")
            }
        }
        .displayName("Wake PC")
        .description("Turns on your PC with Wake-on-LAN.")
    }
}

struct GrimSendClipboardControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "GrimSendClipboardControl") {
            ControlWidgetButton(action: GrimSendClipboardControlIntent()) {
                Label("Clipboard to PC", systemImage: "doc.on.clipboard")
            }
        }
        .displayName("Send Clipboard to PC")
        .description("Sends the clipboard text to your paired PC or Mac.")
    }
}

/// Picks the action when the control is added (long-press › edit to change it later).
struct GrimPCPowerControlConfiguration: ControlConfigurationIntent {
    static var title: LocalizedStringResource { "PC Power" }

    @Parameter(title: "Action", default: .lock) var action: GrimPCPowerChoice

    init() {}
}

struct GrimPCPowerControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(kind: "GrimPCPowerControl",
                                      intent: GrimPCPowerControlConfiguration.self) { configuration in
            ControlWidgetButton(action: GrimPCPowerControlIntent(action: configuration.action)) {
                Label(configuration.action.title, systemImage: configuration.action.symbol)
            }
        }
        .displayName("PC Power")
        .description("Locks, sleeps, restarts or shuts down your paired PC.")
        .promptsForUserConfiguration()
    }
}
