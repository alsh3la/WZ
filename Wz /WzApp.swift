//
//  Wzapp.swift
//
//  Created by rs on 20/07/2026.
//

import SwiftUI

@main
struct Wz: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Must happen before the app finishes launching — registering
        // from a view's .task or onAppear is too late and iOS will just
        // never call the handler.
        BackgroundRefreshScheduler.shared.registerTask()
    }

    var body: some Scene {
        WindowGroup {
            MainAppView()
                .task { await DriveSyncEngine.shared.autoSyncIfDue() }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await DriveSyncEngine.shared.autoSyncIfDue() }
            }
            if newPhase == .background {
                // BGTaskScheduler only holds one pending request per
                // identifier at a time, so (re)submit it here rather
                // than only once at launch — otherwise the first
                // request either gets consumed early or expires long
                // before the app is ever backgrounded again.
                BackgroundRefreshScheduler.shared.scheduleNextRefresh()
            }
        }
    }
}
