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
//    • CDHijri                 – Islamic (Umm al-Qura) calendar helpers
//    • CDReminder              – "remind me before" presets
//    • CDMilestone             – halfway / 100 days left / final week
//
//  Every field added after the first release is Optional, so countdowns saved by
//  older versions (and read by the widget) still decode.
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
    /// true = the date was picked in the Hijri calendar; rows and the editor show it that way.
    var hijri      : Bool? = nil
    /// true = repeats every Hijri year (same Hijri day and time), e.g. Ramadan or Eid.
    /// Takes the place of `repeatDays` when set.
    var hijriYearly: Bool? = nil
    /// Extra alerts before zero, in minutes (see CDReminder.presets). nil / empty = only at zero.
    var reminderOffsets: [Int]? = nil
    /// true = also send a notification at each milestone (halfway, 100 days left, final week).
    var milestoneAlerts: Bool? = nil
    /// Milestones already celebrated in the app for the current round (CDMilestone raw values).
    var celebratedMilestones: [String]? = nil
    /// Last edit, for merging with the PC (CountdownSync.swift). Set by CountdownStore.save.
    var modifiedAt : Date? = nil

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

    var isHijri: Bool { hijri == true }
    var repeatsHijriYearly: Bool { hijriYearly == true }

    var repeats: Bool { repeatsHijriYearly || (repeatDays ?? 0) > 0 }

    /// "Every day", "Every week", "Every 10 days", "Every Hijri year" …
    var repeatLabel: String? {
        repeatsHijriYearly ? "Every Hijri year" : CountdownEvent.repeatLabel(repeatDays)
    }

    /// "1 Ramadan 1448 AH" when the date was picked in the Hijri calendar, else nil.
    var hijriLabel: String? { isHijri ? CDHijri.label(targetDate) : nil }

    /// Reminder offsets in minutes, soonest-to-zero last, without duplicates.
    var reminders: [Int] { Array(Set(reminderOffsets ?? [])).filter { $0 > 0 }.sorted(by: >) }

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
        guard targetDate <= now else { return nil }
        if repeatsHijriYearly {
            // Next Hijri year with the same Hijri day and time of day (354 or 355 days later).
            var years = 1
            var next = CDHijri.adding(years: years, to: targetDate)
            while next <= now && years < 500 {
                years += 1
                next = CDHijri.adding(years: years, to: targetDate)
            }
            var e = self
            e.targetDate = next
            e.createdAt = CDHijri.adding(years: years - 1, to: targetDate)
            e.celebratedMilestones = nil
            return e
        }
        guard let n = repeatDays, n > 0 else { return nil }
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
        e.celebratedMilestones = nil              // a new round gets its own milestones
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
    static let appGroup = AppGroup.id   // resolved at runtime (sideload re-signing renames the group)
    private static var shared: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }

    /// Hex of the current Accent Theme, so the widget can draw "theme" events in the same colour.
    static let themeAccentKey = "CountdownThemeAccentHex"

    static func save(_ events: [CountdownEvent]) {
        let (list, edited) = Self.stamped(events)
        write(list)
        if edited { NotificationCenter.default.post(name: .countdownsEdited, object: nil) }
    }

    /// Stores the list as it is, without edit times.
    static func write(_ events: [CountdownEvent]) {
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

    /// One local notification to schedule.
    struct Planned {
        let id: String
        let fireDate: Date
        let title: String
        let body: String
    }

    /// Everything this event wants scheduled: extra reminders, milestone alerts and the
    /// "time's up" alert itself. Only future dates.
    static func planned(for event: CountdownEvent, now: Date = Date()) -> [Planned] {
        guard event.targetDate > now else { return [] }
        let base = event.id.uuidString
        let title = "\(event.icon.glyph)  \(event.title)"
        var out: [Planned] = []

        for minutes in event.reminders {
            let fire = event.targetDate.addingTimeInterval(-Double(minutes) * 60)
            guard fire > now else { continue }
            out.append(Planned(id: CDReminder.notificationID(base, minutes), fireDate: fire,
                               title: title, body: CDReminder.body(minutes)))
        }

        if event.milestoneAlerts == true {
            for (m, date) in event.milestoneDates() where date > now {
                out.append(Planned(id: m.notificationID(base), fireDate: date,
                                   title: title, body: m.notificationBody))
            }
        }

        let zeroBody = event.repeatLabel.map { "Your countdown has reached zero! Next round starts now (\($0.lowercased()))." }
            ?? "Your countdown has reached zero!"
        out.append(Planned(id: base, fireDate: event.targetDate, title: title, body: zeroBody))
        return out
    }

    /// Every identifier this event could have used, so cancelling is synchronous and complete
    /// (also catches reminders that were switched off since they were scheduled).
    static func allIDs(for event: CountdownEvent) -> [String] {
        let base = event.id.uuidString
        let offsets = Set(CDReminder.presets + (event.reminderOffsets ?? []))
        return [base]
            + offsets.map { CDReminder.notificationID(base, $0) }
            + CDMilestone.allCases.map { $0.notificationID(base) }
    }

    /// Schedule the event's alerts (reminders, milestones and the "time's up" alert).
    /// Identifiers start with the event's UUID, so they can be cancelled later and are
    /// never duplicated (adding the same id replaces it).
    static func schedule(for event: CountdownEvent) {
        planned(for: event).forEach(add)
    }

    private static func add(_ p: Planned) {
        let content = UNMutableNotificationContent()
        content.title = p.title
        content.body  = p.body
        content.sound = .default

        // Pin the time zone so the alert fires at the same absolute moment
        // even if the device changes time zone (travel, DST) after scheduling.
        let comps = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute, .second, .timeZone],
            from: p.fireDate
        )
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let request = UNNotificationRequest(identifier: p.id, content: content, trigger: trigger)

        UNUserNotificationCenter.current().add(request) { error in
            if let error { print("⚠️ Notification scheduling error: \(error)") }
        }
    }

    /// Cancel all of an event's notifications (and clear any that already fired).
    static func cancel(for event: CountdownEvent) {
        let center = UNUserNotificationCenter.current()
        let ids = allIDs(for: event)
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    /// Re-schedule the soonest alerts across all events (useful after cold launch).
    /// Reminders and milestones count toward the same cap, so the total stays
    /// at `maxScheduled` no matter how many alerts each countdown has.
    static func rescheduleAll(_ events: [CountdownEvent]) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: events.flatMap { allIDs(for: $0) })

        let now = Date()
        events
            .flatMap { planned(for: $0, now: now) }
            .sorted { $0.fireDate < $1.fireDate }
            .prefix(maxScheduled)
            .forEach(add)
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
/// notifications (identified by a UUID prefix) are shown; anything else keeps the
/// previous behaviour of being suppressed in the foreground.
final class CountdownNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = CountdownNotificationDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Countdown ids are the event's UUID, optionally followed by "-r60" / "-m-half".
        if UUID(uuidString: String(notification.request.identifier.prefix(36))) != nil {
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

    /// The next appointments as Bluetooth+ reads them, for the welcome screen on the car (CarLink.swift).
    static func nextForCar() -> [[String: Any]] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let start = Date()
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: start.addingTimeInterval(3 * 86400), calendars: nil))
        return events
            .filter { !$0.isAllDay && $0.startDate > start && $0.status != .canceled }
            .sorted { $0.startDate < $1.startDate }
            .prefix(5)
            .map { ["t": $0.title ?? "", "p": $0.location ?? "", "at": Int64($0.startDate.timeIntervalSince1970 * 1000)] }
    }
}

// MARK: - Hijri calendar

/// Helpers for the Islamic calendar (Umm al-Qura, the one used in Saudi Arabia).
/// The target is always stored as a normal Date; Hijri is how it's picked, shown and repeated.
enum CDHijri {
    static var calendar: Calendar {
        var c = Calendar(identifier: .islamicUmmAlQura)
        c.timeZone = .current
        c.locale = .current
        return c
    }

    /// Hijri month names (Muharram … Dhu al-Hijjah) in the device language.
    static var monthNames: [String] { calendar.monthSymbols }

    /// "1 Ramadan 1448 AH" style, in the device language.
    static func label(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.locale = .current
        f.timeZone = .current
        f.dateStyle = .long
        f.timeStyle = .none
        return f.string(from: date)
    }

    static func parts(_ date: Date) -> (year: Int, month: Int, day: Int) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return (c.year ?? 1447, c.month ?? 1, c.day ?? 1)
    }

    static func daysInMonth(year: Int, month: Int) -> Int {
        let cal = calendar
        guard let first = cal.date(from: DateComponents(year: year, month: month, day: 1)),
              let range = cal.range(of: .day, in: .month, for: first) else { return 30 }
        return range.count
    }

    /// A Hijri day at a given time of day (day is clamped to the month's length).
    static func date(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date? {
        let d = min(max(1, day), daysInMonth(year: year, month: month))
        return calendar.date(from: DateComponents(year: year, month: month, day: d, hour: hour, minute: minute))
    }

    /// The next time this Hijri month/day comes round after `now`.
    static func next(month: Int, day: Int, hour: Int = 0, minute: Int = 0, after now: Date = Date()) -> Date {
        let year = parts(now).year
        for y in year...(year + 2) {
            if let d = date(year: y, month: month, day: day, hour: hour, minute: minute), d > now { return d }
        }
        return now
    }

    /// Same Hijri day and time, `years` Hijri years later.
    static func adding(years: Int, to date: Date) -> Date {
        calendar.date(byAdding: .year, value: years, to: date) ?? date.addingTimeInterval(Double(years) * 354 * 86_400)
    }

    struct Preset: Identifiable {
        var id: String { name }
        let name: String
        let month: Int
        let day: Int
        let emoji: String
    }

    /// Common dates, each starting at the beginning of that Hijri day.
    static let presets: [Preset] = [
        Preset(name: "Ramadan",          month: 9,  day: 1,  emoji: "🌙"),
        Preset(name: "Eid al-Fitr",      month: 10, day: 1,  emoji: "🎉"),
        Preset(name: "Day of Arafah",    month: 12, day: 9,  emoji: "🕋"),
        Preset(name: "Eid al-Adha",      month: 12, day: 10, emoji: "🐑"),
        Preset(name: "Islamic New Year", month: 1,  day: 1,  emoji: "✨"),
        Preset(name: "Ashura",           month: 1,  day: 10, emoji: "🌙"),
    ]
}

// MARK: - Reminders

enum CDReminder {
    /// Minutes before zero offered in the editor.
    static let presets: [Int] = [10, 60, 1_440, 4_320, 10_080]
    /// What new countdowns start with.
    static let defaultOffsets: [Int] = [1_440]

    /// "10 min", "1 hour", "1 day", "3 days", "1 week"
    static func label(_ minutes: Int) -> String {
        switch minutes {
        case ..<60:       return "\(minutes) min"
        case 60:          return "1 hour"
        case ..<1_440:    return "\(minutes / 60) hours"
        case 1_440:       return "1 day"
        case 10_080:      return "1 week"
        default:          return minutes % 10_080 == 0 ? "\(minutes / 10_080) weeks" : "\(minutes / 1_440) days"
        }
    }

    static func body(_ minutes: Int) -> String { "Coming up in \(label(minutes))." }

    static func notificationID(_ base: String, _ minutes: Int) -> String { "\(base)-r\(minutes)" }
}

// MARK: - Milestones

enum CDMilestone: String, CaseIterable {
    case halfway = "half"
    case hundredDays = "100d"
    case finalWeek = "week"

    var title: String {
        switch self {
        case .halfway:     return "Halfway there"
        case .hundredDays: return "100 days to go"
        case .finalWeek:   return "Final week"
        }
    }

    var symbol: String {
        switch self {
        case .halfway:     return "circle.lefthalf.filled"
        case .hundredDays: return "flag.fill"
        case .finalWeek:   return "flag.checkered"
        }
    }

    var notificationBody: String {
        switch self {
        case .halfway:     return "Halfway there. The wait is 50% done."
        case .hundredDays: return "100 days to go."
        case .finalWeek:   return "Final week. 7 days to go."
        }
    }

    func notificationID(_ base: String) -> String { "\(base)-m-\(rawValue)" }
}

extension CountdownEvent {
    /// When each milestone happens for the current round. A milestone is skipped when the
    /// countdown was created after it (a 5-day countdown has no "100 days to go").
    func milestoneDates() -> [(CDMilestone, Date)] {
        let cal = Calendar.current
        var out: [(CDMilestone, Date)] = []
        if let createdAt, targetDate.timeIntervalSince(createdAt) >= 2 * 86_400 {
            out.append((.halfway, createdAt.addingTimeInterval(targetDate.timeIntervalSince(createdAt) / 2)))
        }
        let start = createdAt ?? .distantPast
        if let d = cal.date(byAdding: .day, value: -100, to: targetDate), d > start {
            out.append((.hundredDays, d))
        }
        if let d = cal.date(byAdding: .day, value: -7, to: targetDate), d > start {
            out.append((.finalWeek, d))
        }
        return out.sorted { $0.1 < $1.1 }
    }

    /// The most recent milestone already reached (still counting down), for the badge.
    func currentMilestone(now: Date = Date()) -> CDMilestone? {
        guard targetDate > now else { return nil }
        return milestoneDates().last(where: { $0.1 <= now })?.0
    }

    /// A milestone reached in the last two weeks that hasn't been celebrated in the app yet.
    func milestoneToCelebrate(now: Date = Date()) -> CDMilestone? {
        guard targetDate > now, let hit = milestoneDates().last(where: { $0.1 <= now }),
              now.timeIntervalSince(hit.1) < 14 * 86_400,
              !(celebratedMilestones ?? []).contains(hit.0.rawValue) else { return nil }
        return hit.0
    }

    /// Marks every milestone reached so far as celebrated (so older ones don't pop up later).
    mutating func markMilestonesCelebrated(now: Date = Date()) {
        let reached = milestoneDates().filter { $0.1 <= now }.map { $0.0.rawValue }
        celebratedMilestones = Array(Set((celebratedMilestones ?? []) + reached)).sorted()
    }
}
