//
//  RSSNotifier.swift
//  Grim
//
//  Created by rs on 26/10/2026.
//


//
//  RSSNotifications.swift
//  Local notifications for new RSS articles + background refresh so they arrive
//  while the app is closed.
//
//  Setup (once):
//    1. Target → Signing & Capabilities → + Capability → Background Modes → "Background fetch".
//    2. Info.plist:
//         BGTaskSchedulerPermittedIdentifiers = [ "com.RS.Grrim.rssrefresh" ]   (must equal `taskID`)
//    3. Call `RSSBackgroundRefresh.register()` once at launch — in the App's init() or
//       application(_:didFinishLaunchingWithOptions:). It must run before launch finishes.
//

import UIKit
import UserNotifications
import BackgroundTasks

// MARK: - Notifications

enum RSSNotifier {
    /// Settings toggle (RSS sheet). On by default.
    static let enabledKey = "rss_notifications_enabled"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// Asks for permission the first time only; later calls do nothing.
    static func requestAuthorizationIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    /// One summary notification per refresh that found new articles. Skipped while the app is
    /// on screen (the Inbox already shows them) and when notifications are off or denied.
    @MainActor
    static func notify(_ items: [InboxItem]) async {
        guard isEnabled, !items.isEmpty,
              UIApplication.shared.applicationState != .active else { return }

        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else { return }

        let feeds = RSSFeedEngine.shared.feeds
        func feedName(_ item: InboxItem) -> String? {
            guard let id = item.feedID,
                  let title = feeds.first(where: { $0.id == id })?.title, !title.isEmpty else { return nil }
            return title
        }

        let content = UNMutableNotificationContent()
        content.sound = .default
        content.threadIdentifier = "rss"
        if items.count == 1, let item = items.first {
            content.title = feedName(item) ?? "New article"
            content.body = item.title
        } else {
            content.title = "\(items.count) new articles"
            content.body = items.prefix(3).map(\.title).joined(separator: "\n")
        }

        let request = UNNotificationRequest(identifier: "rss-\(UUID().uuidString)", content: content, trigger: nil)
        try? await center.add(request)
    }
}

// MARK: - Background refresh

enum RSSBackgroundRefresh {
    /// Must match an entry in Info.plist → BGTaskSchedulerPermittedIdentifiers.
    static let taskID = "com.RS.Grrim.rssrefresh"

    /// Call once at launch, before the app finishes launching.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(task)
        }
    }

    /// Asks iOS for a refresh no sooner than ~30 min from now. iOS decides the real time.
    /// Re-submitting replaces any pending request, so it is safe to call often.
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: taskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func handle(_ task: BGAppRefreshTask) {
        schedule()   // queue the next one first, so a crash or expiry doesn't end the chain

        let work = Task { @MainActor in
            await RSSFeedEngine.shared.refreshAll()   // posts the notification when there's news
            if !Task.isCancelled { task.setTaskCompleted(success: true) }
        }
        task.expirationHandler = {
            work.cancel()
            task.setTaskCompleted(success: false)
        }
    }
}