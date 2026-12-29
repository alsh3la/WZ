//
//  Grimapp.swift
//
//  Created by rs on 20/07/2026.
//

import SwiftUI
import UIKit

/// Reports which orientations the app allows right now. The streaming player locks landscape while
/// it boots (see OrientationController.swift); at all other times this returns the Info.plist set.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Lets countdown notifications show as a banner while the app is open
        // (CountdownEvent.swift). Skipped automatically if a delegate is already set.
        NotificationManager.installDelegate()
        return true
    }

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationController.mask
    }
}

@main
struct Wz: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var router = IncomingURLRouter.shared

    init() {
        // Must happen before the app finishes launching — registering
        // from a view's .task or onAppear is too late and iOS will just
        // never call the handler.
        BackgroundRefreshScheduler.shared.registerTask()
        RSSBackgroundRefresh.register()   // new-article notifications (RSSNotifications.swift)
        ThunderAutomation.registerBackgroundTasks()   // scheduled Thunder rules (ThunderAutomation.swift)
    }

    var body: some Scene {
        WindowGroup {
            MainAppView()
                .sheet(item: $router.pendingLinkChoice) { link in
                    LinkChoiceSheet(
                        link: link,
                        onOpenBrowser: { router.openInBrowser(link.url) },
                        onSave: { router.saveBookmark(link.url) }
                    )
                }
                .streamSyncApprovalAlert()   // asks before merging another device's stream data
                .thunderRootAlerts()         // result of opening a .thunder rules file
                .task {
                    // API keys: load overrides + the encrypted cache, then pull keys.json from R2 in
                    // the background (APIKeySync; never blocks the rest of launch).
                    await APIKeyStatusCenter.shared.start()
                    Task { await APIKeyStatusCenter.shared.syncNow(.launch) }
                    ExtensionBridge.shared.activate()   // starts the extension receiver if it's turned on
                    // Thunder: find runs a crash interrupted, then start On Import / folder / schedule triggers.
                    await ThunderModel.shared.recoverAtLaunch()
                    ThunderAutomation.shared.start()
                    await DriveSyncEngine.shared.autoSyncIfDue()
                    // Drop: listen while Grim is open, so clipboard text and files from the PC/Mac arrive.
                    LibraryDropView.configureDrop()
                    CountdownSync.shared.start()
                    DropSession.shared.appBecameActive()
                }
                .onOpenURL { url in
                    // A .thunder rules file opened from Files / the share sheet (opened in place).
                    if url.isFileURL, url.pathExtension.lowercased() == "thunder" {
                        Task { await ThunderModel.shared.importRules(url, fromRoot: true) }
                        return
                    }
                    // grim://open?url=… — a link sent from the iOS share sheet extension
                    if IncomingURLRouter.shared.handle(url) { return }
                    // RSinfinity://open?url=… — the QR code from the Chrome extension
                    ExtensionBridge.shared.handleDeepLink(url)
                }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await DriveSyncEngine.shared.autoSyncIfDue() }
                // keys.json check, throttled to once per 15 min inside APIKeySync.
                Task { await APIKeyStatusCenter.shared.syncNow(.foreground) }
                // Bookmarks saved from the share sheet while Grim was closed.
                Task { @MainActor in BookmarkStore.shared.importPending() }
                DropSession.shared.appBecameActive()
                // Weapon loadouts: at most every 6 h, and a moment after opening.
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    await BackgroundRefreshScheduler.shared.refreshOnForegroundIfNeeded()
                }
            }
            if newPhase == .background {
                // BGTaskScheduler only holds one pending request per
                // identifier at a time, so (re)submit it here rather
                // than only once at launch — otherwise the first
                // request either gets consumed early or expires long
                // before the app is ever backgrounded again.
                BackgroundRefreshScheduler.shared.scheduleNextRefresh()
                RSSBackgroundRefresh.schedule()
                Task { ThunderAutomation.scheduleBackgroundTask(await ThunderStore.shared.rules()) }
                DropSession.shared.appEnteredBackground()
            }
        }
    }
}
