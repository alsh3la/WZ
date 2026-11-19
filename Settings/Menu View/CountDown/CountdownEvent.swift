//
//  CountdownEvent.swift
//  Grim
//
//  Created by rs on 26/10/2026.
//
//  Countdowns, part 1 of 4: data and services (no views).
//    • CountdownEvent          – the model (Codable, stored as JSON)
//    • cdAccentColor(_:)       – "theme" / hex → Color
//    • CountdownStore          – persistence (app + widget App Group copy)
//    • NotificationManager     – "time's up" local notifications
//    • CalendarImportManager   – EventKit access + upcoming events
//
//  Other parts: CountdownStyle.swift (shared look), CountdownView.swift (main screen),
//  CountdownEditor.swift (add / edit / calendar import sheets).
//

import SwiftUI
import UserNotifications
import EventKit
import WidgetKit

// MARK: - Model

struct CountdownEvent: Identifiable, Codable, Equatable {
    var id         = UUID()
    var title      : String
    var emoji      : String
    var targetDate : Date
    /// "theme" follows the live Accent Theme (Settings); any other value is a fixed hex.
    var accentHex  : String = CountdownEvent.themeAccent
    /// Freeform label shown as a small badge on the card. Imported events
    /// default this to the source calendar's name (e.g. "Work", "Family");
    /// manually-created events leave it nil. Editable afterward either way.
    var category   : String? = nil
    /// When the countdown was created; drives the progress line. nil for events saved
    /// before this field existed (they simply show no progress).
    var createdAt  : Date? = nil
    /// Repeat: after the countdown reaches zero it starts again this many days later
    /// (same time of day). nil / 0 = one-off.
    var repeatDays : Int? = nil

    static let themeAccent  = "theme"
    /// Old default (Violet) — events saved with it are migrated to "theme".
    static let legacyAccent = "#7B6FFF"

    var accentColor: Color { cdAccentColor(accentHex) }

    /// Typed view of `emoji` (which now stores CountdownIcon's raw string — plain emoji still valid).
    var icon: CountdownIcon { CountdownIcon(raw: emoji) }

    var isPast: Bool { targetDate < Date() }

    var trimmedCategory: String? {
        guard let c = category?.trimmingCharacters(in: .whitespaces), !c.isEmpty else { return nil }
        return c
    }

    func components(now: Date = Date()) -> (days: Int, hours: Int, minutes: Int, seconds: Int) {
        let diff = max(0, Int(targetDate.timeIntervalSince(now)))
        return (diff / 86400, (diff % 86400) / 3600, (diff % 3600) / 60, diff % 60)
    }

    var repeats: Bool { (repeatDays ?? 0) > 0 }

    /// "Every day", "Every week", "Every 10 days" …
    var repeatLabel: String? { CountdownEvent.repeatLabel(repeatDays) }

    static func repeatLabel(_ days: Int?) -> String? {
        guard let n = days, n > 0 else { return nil }
        switch n {
        case 1:   return "Every day"
        case 7:   return "Every week"
        case 14:  return "Every 2 weeks"
        case 365: return "Every year"
        default:  return n % 7 == 0 && n <= 70 ? "Every \(n / 7) weeks" : "Every \(n) days"
        }
    }

    /// For a repeating countdown that has ended: the same event moved to its next
    /// occurrence after `now` (whole multiples of `repeatDays`, keeping the time of day).
    /// `createdAt` becomes the occurrence that just ended, so progress restarts from 0.
    /// nil when the event doesn't repeat or hasn't ended yet.
    func nextOccurrence(after now: Date = Date()) -> CountdownEvent? {
        guard let n = repeatDays, n > 0, targetDate <= now else { return nil }
        let cal = Calendar.current
        let elapsed = cal.dateComponents([.day], from: targetDate, to: now).day ?? 0
        var steps = elapsed / n + 1
        var next = cal.date(byAdding: .day, value: steps * n, to: targetDate) ?? targetDate
        while next <= now {                       // DST / partial-day edge cases
            steps += 1
            next = cal.date(byAdding: .day, value: steps * n, to: targetDate) ?? now.addingTimeInterval(86_400)
        }
        var e = self
        e.targetDate = next
        e.createdAt = cal.date(byAdding: .day, value: -n, to: next)
        return e
    }

    /// 0…1 share of the wait that has passed (needs `createdAt`).
    func progress(now: Date = Date()) -> Double? {
        guard let createdAt, targetDate > createdAt else { return nil }
        let total = targetDate.timeIntervalSince(createdAt)
        return min(1, max(0, now.timeIntervalSince(createdAt) / total))
    }
}

/// Resolves a stored accent value: "theme" (or the legacy violet) → the app's live Accent Theme.
func cdAccentColor(_ hex: String) -> Color {
    if hex == CountdownEvent.themeAccent || hex.caseInsensitiveCompare(CountdownEvent.legacyAccent) == .orderedSame {
        return LibraryTheme.accent
    }
    let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
    guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return LibraryTheme.accent }
    return Color(hex: value)
}

// MARK: - Persistence

enum CountdownStore {
    static let storageKey = "CountdownEvents"
    /// Must match the App Group enabled on BOTH the app and the widget target (and `appGroup` in CountdownWidget.swift).
    static let appGroup = "group.RS.Grim"
    private static var shared: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }

    /// Hex of the current Accent Theme, so the widget can draw "theme" events in the same colour.
    static let themeAccentKey = "CountdownThemeAccentHex"

    static func save(_ events: [CountdownEvent]) {
        guard let data = try? JSONEncoder().encode(events) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
        shared.set(data, forKey: storageKey)            // the widget reads this copy
        shared.set(themeAccentHex(), forKey: themeAccentKey)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Re-sends the theme colour (call when the Accent Theme changes) and refreshes the widget.
    static func syncThemeToWidget() {
        shared.set(themeAccentHex(), forKey: themeAccentKey)
        WidgetCenter.shared.reloadAllTimelines()
    }

    private static func themeAccentHex() -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(LibraryTheme.accent).getRed(&r, green: &g, blue: &b, alpha: &a)
        let c = { (v: CGFloat) in Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", c(r), c(g), c(b))
    }

    static func load() -> [CountdownEvent] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let events = try? JSONDecoder().decode([CountdownEvent].self, from: data)
        else { return [] }

        // First launch after adding the widget: copy existing events into the shared container once.
        if shared.data(forKey: storageKey) == nil {
            shared.set(data, forKey: storageKey)
            WidgetCenter.shared.reloadAllTimelines()
        }

        // Migrate old events that were saved with the legacy violet default
        // so they follow the theme accent like new events do.
        var migrated = events
        var changed  = false
        for i in migrated.indices
        where migrated[i].accentHex.caseInsensitiveCompare(CountdownEvent.legacyAccent) == .orderedSame {
            migrated[i].accentHex = CountdownEvent.themeAccent
            changed = true
        }
        // Repeating countdowns that ended while the app was closed start their next round.
        if !rollRepeating(&migrated).isEmpty { changed = true }
        if changed { save(migrated) }
        return migrated
    }

    /// Moves every ended repeating countdown to its next occurrence (in place).
    /// Returns the moved events so their notifications can be rescheduled. Does not save.
    @discardableResult
    static func rollRepeating(_ events: inout [CountdownEvent], now: Date = Date()) -> [CountdownEvent] {
        var moved: [CountdownEvent] = []
        for i in events.indices {
            if let next = events[i].nextOccurrence(after: now) {
                events[i] = next
                moved.append(next)
            }
        }
        return moved
    }
}

// MARK: - Notification Manager

enum NotificationManager {

    /// iOS keeps only the 64 soonest pending local notifications per app and
    /// silently drops the rest. Other features (RSS, loadout alerts) share that
    /// budget, so countdowns are capped well under it.
    static let maxScheduled = 50

    /// Asks for permission only if the user hasn't answered yet, then reports
    /// whether notifications are allowed. Safe to call repeatedly and safe
    /// alongside other features that also request permission.
    static func requestPermission(completion: ((Bool) -> Void)? = nil) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                DispatchQueue.main.async { completion?(true) }
            case .denied:
                DispatchQueue.main.async { completion?(false) }
            default: // .notDetermined
                center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                    DispatchQueue.main.async { completion?(granted) }
                }
            }
        }
    }

    /// Schedule a "time's up" local notification for the given event.
    /// Uses the event's UUID as the identifier so it can be cancelled later and
    /// is never duplicated (adding the same id replaces it).
    static func schedule(for event: CountdownEvent) {
        guard event.targetDate > Date() else { return }

        let content = UNMutableNotificationContent()
        content.title = "\(event.icon.glyph)  \(event.title)"
        content.body  = event.repeatLabel.map { "Your countdown has reached zero! Next round starts now (\($0.lowercased()))." }
            ?? "Your countdown has reached zero!"
        content.sound = .default

        // Pin the time zone so the alert fires at the same absolute moment
        // even if the device changes time zone (travel, DST) after scheduling.
        let comps = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute, .second, .timeZone],
            from: event.targetDate
        )
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let request = UNNotificationRequest(identifier: event.id.uuidString, content: content, trigger: trigger)

        UNUserNotificationCenter.current().add(request) { error in
            if let error { print("⚠️ Notification scheduling error: \(error)") }
        }
    }

    /// Cancel a previously scheduled notification (and clear it from
    /// Notification Center if it already fired).
    static func cancel(for event: CountdownEvent) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [event.id.uuidString])
        center.removeDeliveredNotifications(withIdentifiers: [event.id.uuidString])
    }

    /// Re-schedule notifications for the soonest upcoming events
    /// (useful after cold launch). Capped at `maxScheduled`.
    static func rescheduleAll(_ events: [CountdownEvent]) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: events.map { $0.id.uuidString })

        events
            .filter { !$0.isPast }
            .sorted { $0.targetDate < $1.targetDate }
            .prefix(maxScheduled)
            .forEach { schedule(for: $0) }
    }

    /// Installs the foreground-presentation delegate. Called once from
    /// AppDelegate.didFinishLaunching (GrimApp.swift). If another part of the
    /// app already set a delegate, this leaves it alone.
    static func installDelegate() {
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil {
            center.delegate = CountdownNotificationDelegate.shared
        }
    }
}

// MARK: - Foreground presentation

/// Without a delegate iOS suppresses notifications while the app is open, so a
/// countdown hitting zero on screen produced no banner or sound. Countdown
/// notifications (identified by a UUID) are shown; anything else keeps the
/// previous behaviour of being suppressed in the foreground.
final class CountdownNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = CountdownNotificationDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        if UUID(uuidString: notification.request.identifier) != nil {
            completionHandler([.banner, .list, .sound])
        } else {
            completionHandler([])
        }
    }
}

// MARK: - Calendar Import Manager

enum CalendarImportManager {

    // One shared store: a fresh EKEventStore queried right after its own first-time
    // authorization can return events whose .calendar is still nil.
    private static let store = EKEventStore()

    /// Requests calendar access, using the modern per-object API on iOS 17+
    /// and falling back to the classic API on older versions.
    static func requestAccess(completion: @escaping (Bool) -> Void) {
        if #available(iOS 17.0, *) {
            store.requestFullAccessToEvents { granted, _ in
                DispatchQueue.main.async { completion(granted) }
            }
        } else {
            store.requestAccess(to: .event) { granted, _ in
                DispatchQueue.main.async { completion(granted) }
            }
        }
    }

    /// Upcoming events over the next `monthsAhead` months, soonest first.
    /// Assumes access has already been granted via requestAccess(completion:).
    static func fetchUpcomingEvents(monthsAhead: Int = 12) -> [EKEvent] {
        let start = Date()
        guard let end = Calendar.current.date(byAdding: .month, value: monthsAhead, to: start) else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate)
            .filter { $0.startDate > start }
            .sorted { $0.startDate < $1.startDate }
    }
}
