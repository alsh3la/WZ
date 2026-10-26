//
//  CountdownEvent.swift
//  Grim
//
//  Created by rs on 26/10/2026.
//


import SwiftUI
import UserNotifications
import EventKit

// MARK: - Model

struct CountdownEvent: Identifiable, Codable {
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

    static let themeAccent  = "theme"
    /// Old default (Violet) — events saved with it are migrated to "theme".
    static let legacyAccent = "#7B6FFF"

    var accentColor: Color { cdAccentColor(accentHex) }

    var isPast: Bool { targetDate < Date() }

    func components() -> (days: Int, hours: Int, minutes: Int, seconds: Int) {
        let diff = max(0, Int(targetDate.timeIntervalSinceNow))
        return (diff / 86400, (diff % 86400) / 3600, (diff % 3600) / 60, diff % 60)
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

// MARK: - Notification Manager

enum NotificationManager {

    /// iOS keeps only the 64 soonest pending local notifications per app and
    /// silently drops the rest. Other features (RSS, loadout alerts) share that
    /// budget, so countdowns are capped well under it.
    static let maxScheduled = 50

    /// Asks for permission only if the user hasn't answered yet, then reports
    /// whether notifications are allowed. Safe to call repeatedly and safe
    /// alongside other features that also request permission.
    /// (Scheduling before the answer arrives used to silently fail on first run.)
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
    /// Uses the event's UUID as the notification identifier so it can be
    /// cancelled later and is never duplicated (adding the same id replaces it).
    static func schedule(for event: CountdownEvent) {
        guard event.targetDate > Date() else { return }

        let content = UNMutableNotificationContent()
        content.title = "\(event.emoji)  \(event.title)"
        content.body  = "Your countdown has reached zero!"
        content.sound = .default

        // Pin the time zone so the alert fires at the same absolute moment
        // even if the device changes time zone (travel, DST) after scheduling.
        let comps = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute, .second, .timeZone],
            from: event.targetDate
        )
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let request = UNNotificationRequest(
            identifier: event.id.uuidString,
            content: content,
            trigger: trigger
        )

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

    // A fresh EKEventStore() queried immediately after its own first-time
    // authorization grant can return EKEvent objects whose .calendar is
    // still nil — the store hasn't finished syncing its calendar list yet.
    // requestAccess and fetchUpcomingEvents used to create separate
    // instances, which made that race the common case rather than an edge
    // case. Sharing one instance means fetchUpcomingEvents queries the same
    // store that was actually granted access and has had time to settle.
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

// MARK: - Design Tokens

private extension Color {
    // Mapped onto the app's own theme (LibraryTheme / Accent Theme / Menu tokens).
    static var cdBgCard      : Color { LibraryTheme.card }                 // cards, list rows
    static var cdBgElevated  : Color { LibraryTheme.bar }                  // inputs, unselected chips
    static var cdAccent      : Color { LibraryTheme.accent }               // follows Settings → Accent Theme
    static var cdBorder      : Color { Color.white.opacity(0.08) }         // hairlines (same as Menu dividers)
    static var cdTextPrimary : Color { .white }
    static var cdTextSecond  : Color { LibraryTheme.secondary }
    static var cdTextMuted   : Color { Color(hex: 0x76767F) }
    static var cdSuccess     : Color { Color(hex: 0x3DDBB5) }
    static var cdDanger      : Color { LibraryTheme.danger }
}

// MARK: - Main View

struct CountdownView: View {

    @Environment(\.dismiss) private var dismiss

    @State private var events       : [CountdownEvent] = CountdownView.loadEvents()
    @State private var showAdd       = false
    @State private var showImportCalendar = false
    @State private var eventToEdit   : CountdownEvent? = nil
    // FIX: Lifted delete confirmation state to parent so the card
    //      is not destroyed before the dialog action can fire.
    @State private var eventToDelete : CountdownEvent? = nil
    @State private var tick          = false
    /// Group the list into "Upcoming" and "Completed" sections.
    @AppStorage("cdSplitSections") private var splitSections = false

    // Multi-select state
    @State private var isSelectMode          = false
    @State private var selectedIDs           : Set<UUID> = []
    @State private var showDeleteSelectedConfirm = false
    @State private var showWipeAllConfirm        = false

    let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationView {
            ZStack {
                LibraryBackground().ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 14) {

                        // ── Summary header card ─────────────────────────────
                        SummaryCard(events: events)
                            .padding(.horizontal, 16)
                            .padding(.top, 4)

                        // ── Event cards ─────────────────────────────────────
                        if events.isEmpty {
                            EmptyStateCard()
                                .padding(.horizontal, 16)
                                .padding(.top, 24)
                        } else {
                            if splitSections {
                                let upcoming  = events.filter { !$0.isPast }.sorted { $0.targetDate < $1.targetDate }
                                let completed = events.filter {  $0.isPast }.sorted { $0.targetDate > $1.targetDate }

                                if !upcoming.isEmpty {
                                    CountdownSectionHeader(title: "Upcoming", count: upcoming.count)
                                    ForEach(upcoming) { eventCard($0) }
                                }
                                if !completed.isEmpty {
                                    CountdownSectionHeader(title: "Completed", count: completed.count)
                                    ForEach(completed) { eventCard($0) }
                                }
                            } else {
                                ForEach(events) { eventCard($0) }
                            }
                        }

                        Spacer(minLength: 100)
                    }
                    .padding(.top, 8)
                }
            }
            .navigationTitle("Countdowns")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if isSelectMode {
                        Button("Cancel") {
                            withAnimation { isSelectMode = false }
                            selectedIDs.removeAll()
                        }
                        .foregroundColor(.cdAccent)
                    } else {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(.cdAccent)
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if isSelectMode {
                        Button {
                            showDeleteSelectedConfirm = true
                        } label: {
                            Text(selectedIDs.isEmpty ? "Delete" : "Delete (\(selectedIDs.count))")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(selectedIDs.isEmpty ? .cdTextMuted : .cdDanger)
                        }
                        .disabled(selectedIDs.isEmpty)
                    } else {
                        Menu {
                            Button {
                                showAdd = true
                            } label: {
                                Label("New Countdown", systemImage: "plus")
                            }
                            Button {
                                showImportCalendar = true
                            } label: {
                                Label("Import From Calendar", systemImage: "calendar.badge.plus")
                            }
                            if !events.isEmpty {
                                Divider()
                                Button {
                                    withAnimation { splitSections.toggle() }
                                } label: {
                                    Label(splitSections ? "Show Single List" : "Split Upcoming / Completed",
                                          systemImage: splitSections ? "list.bullet" : "rectangle.split.1x2")
                                }
                                Button {
                                    withAnimation { isSelectMode = true }
                                } label: {
                                    Label("Select Events", systemImage: "checkmark.circle")
                                }
                                Button(role: .destructive) {
                                    showWipeAllConfirm = true
                                } label: {
                                    Label("Delete All", systemImage: "trash")
                                }
                            }
                        } label: {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 22, weight: .medium))
                                .foregroundColor(.cdAccent)
                        }
                    }
                }
            }
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
        .sheet(isPresented: $showAdd) {
            AddEventSheet { newEvent in
                events.insert(newEvent, at: 0)
                CountdownView.saveEvents(events)
                NotificationManager.schedule(for: newEvent)
            }
        }
        .sheet(isPresented: $showImportCalendar) {
            // Notifications are NOT scheduled per event here: "Import All" can add
            // hundreds at once and iOS only keeps 64. They're scheduled once, capped
            // to the soonest, when this sheet closes (see onChange below).
            ImportFromCalendarSheet { newEvent in
                events.insert(newEvent, at: 0)
                CountdownView.saveEvents(events)
            }
        }
        .onChange(of: showImportCalendar) { _, isShowing in
            if !isShowing { NotificationManager.rescheduleAll(events) }
        }
        .sheet(item: $eventToEdit) { event in
            EditEventSheet(event: event) { updatedEvent in
                save(updatedEvent)
            }
        }
        // FIX: Single confirmation dialog lives on the parent view,
        //      safely outside the ForEach. The card being removed from
        //      the list no longer tears down the dialog before it fires.
        .confirmationDialog(
            "Delete \"\(eventToDelete?.title ?? "")\"?",
            isPresented: Binding(
                get: { eventToDelete != nil },
                set: { if !$0 { eventToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let event = eventToDelete {
                    delete(event)
                }
                eventToDelete = nil
            }
            Button("Cancel", role: .cancel) {
                eventToDelete = nil
            }
        }
        .confirmationDialog(
            "Delete \(selectedIDs.count) event\(selectedIDs.count == 1 ? "" : "s")?",
            isPresented: $showDeleteSelectedConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { deleteSelected() }
            Button("Cancel", role: .cancel) { }
        }
        .confirmationDialog(
            "Delete all \(events.count) events? This cannot be undone.",
            isPresented: $showWipeAllConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete All", role: .destructive) { wipeAll() }
            Button("Cancel", role: .cancel) { }
        }
        .onReceive(timer) { _ in tick.toggle() }
        .onAppear {
            // Reschedule only after the permission answer is known — doing both at once
            // made the first-ever launch add requests before authorization and lose them.
            NotificationManager.requestPermission { granted in
                if granted { NotificationManager.rescheduleAll(events) }
            }
        }
    }

    @ViewBuilder
    private func eventCard(_ event: CountdownEvent) -> some View {
        EventCard(
            event: event,
            tick: tick,
            isSelectMode: isSelectMode,
            isSelected: selectedIDs.contains(event.id),
            onEdit: { eventToEdit = event },
            // Store the event to delete; the parent confirmation dialog calls delete(_:).
            onDelete: { eventToDelete = event },
            onToggleSelect: { toggleSelection(event.id) }
        )
        .padding(.horizontal, 16)
    }

    private func delete(_ event: CountdownEvent) {
        NotificationManager.cancel(for: event)
        events.removeAll { $0.id == event.id }
        CountdownView.saveEvents(events)
    }

    private func toggleSelection(_ id: UUID) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func deleteSelected() {
        for event in events where selectedIDs.contains(event.id) {
            NotificationManager.cancel(for: event)
        }
        events.removeAll { selectedIDs.contains($0.id) }
        CountdownView.saveEvents(events)
        selectedIDs.removeAll()
        isSelectMode = false
    }

    private func wipeAll() {
        events.forEach { NotificationManager.cancel(for: $0) }
        events.removeAll()
        CountdownView.saveEvents(events)
        selectedIDs.removeAll()
        isSelectMode = false
    }

    private func save(_ updatedEvent: CountdownEvent) {
        NotificationManager.cancel(for: updatedEvent)
        if let idx = events.firstIndex(where: { $0.id == updatedEvent.id }) {
            events[idx] = updatedEvent
        }
        CountdownView.saveEvents(events)
        NotificationManager.schedule(for: updatedEvent)
    }

    // MARK: Persistence
    private static let storageKey = "CountdownEvents"

    static func saveEvents(_ events: [CountdownEvent]) {
        if let data = try? JSONEncoder().encode(events) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    static func loadEvents() -> [CountdownEvent] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let events = try? JSONDecoder().decode([CountdownEvent].self, from: data)
        else { return [] }

        // Migrate old events that were saved with the legacy violet default
        // so they follow the theme accent like new events do.
        var migrated = events
        var changed  = false
        for i in migrated.indices
        where migrated[i].accentHex.caseInsensitiveCompare(CountdownEvent.legacyAccent) == .orderedSame {
            migrated[i].accentHex = CountdownEvent.themeAccent
            changed = true
        }
        if changed { saveEvents(migrated) }
        return migrated
    }
}

// MARK: - Section Header (split mode)

private struct CountdownSectionHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 12, weight: .bold))
                .tracking(1.2)
                .foregroundColor(.cdTextMuted)
            Text("\(count)")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.cdAccent)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.cdAccent.opacity(0.15)))
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
    }
}

// MARK: - Summary Header Card

private struct SummaryCard: View {
    let events: [CountdownEvent]

    private var nextEvent: CountdownEvent? {
        events.filter { !$0.isPast }.min(by: { $0.targetDate < $1.targetDate })
    }

    var body: some View {
        ZStack(alignment: .topLeading) {

            // Glow blob
            Circle()
                .fill(Color.cdAccent.opacity(0.10))
                .frame(width: 140, height: 140)
                .offset(x: -30, y: -30)
                .blur(radius: 20)

            HStack(spacing: 0) {
                // Left: stats
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(events.filter { !$0.isPast }.count)")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundColor(.cdTextPrimary)

                    Text(events.filter { !$0.isPast }.count == 1 ? "upcoming event" : "upcoming events")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.cdTextMuted)
                }
                .padding(.leading, 18)
                .padding(.vertical, 18)

                // Divider
                Rectangle()
                    .fill(Color.cdBorder)
                    .frame(width: 0.5)
                    .padding(.vertical, 14)
                    .padding(.horizontal, 16)

                // Right: next up
                VStack(alignment: .leading, spacing: 4) {
                    Label("Next up", systemImage: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.cdAccent)

                    Text(nextEvent?.title ?? "—")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.cdTextPrimary)
                        .lineLimit(1)

                    if let next = nextEvent {
                        Text(next.targetDate, style: .relative)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.cdTextMuted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 18)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(Color.cdBgCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .strokeBorder(Color.cdBorder, lineWidth: 1)
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }
}

// MARK: - Event Card

private struct EventCard: View {
    let event          : CountdownEvent
    let tick           : Bool
    let isSelectMode   : Bool
    let isSelected     : Bool
    let onEdit         : () -> Void
    let onDelete       : () -> Void
    let onToggleSelect : () -> Void

    // FIX: Removed @State private var showDeleteConfirm — state is now
    //      owned by CountdownView to prevent the card destroying its own
    //      confirmation dialog before the delete action fires.

    var body: some View {
        let c = event.components()
        let accent = event.accentColor

        ZStack(alignment: .topTrailing) {

            VStack(spacing: 0) {

                // ── Title row ───────────────────────────────────────────────
                HStack(spacing: 12) {
                    if isSelectMode {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 20))
                            .foregroundColor(isSelected ? .cdAccent : .cdTextMuted)
                            .transition(.scale.combined(with: .opacity))
                    }

                    // Icon badge
                    ZStack {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(accent.opacity(0.13))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(accent.opacity(0.30), lineWidth: 1)
                            )
                            .frame(width: 38, height: 38)

                        Text(event.emoji)
                            .font(.system(size: 18))
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.title)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.cdTextPrimary)
                            .lineLimit(1)

                        Text(event.targetDate.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(.cdTextMuted)

                        if let category = event.category, !category.isEmpty {
                            Text(category.uppercased())
                                .font(.system(size: 9, weight: .bold))
                                .tracking(0.5)
                                .foregroundColor(accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(accent.opacity(0.15)))
                                .padding(.top, 2)
                        }
                    }

                    Spacer()

                    // Status badge
                    if event.isPast {
                        Label("Done", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.cdSuccess)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule().fill(Color.cdSuccess.opacity(0.12))
                                    .overlay(Capsule().strokeBorder(Color.cdSuccess.opacity(0.25), lineWidth: 1))
                            )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 14)

                // ── Divider ─────────────────────────────────────────────────
                Rectangle()
                    .fill(Color.cdBorder)
                    .frame(height: 0.5)
                    .padding(.horizontal, 0)

                // ── Countdown digits ────────────────────────────────────────
                if event.isPast {
                    HStack {
                        Spacer()
                        Text("Event has passed")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.cdTextMuted)
                        Spacer()
                    }
                    .padding(.vertical, 18)
                } else {
                    HStack(spacing: 0) {
                        CountUnit(value: c.days,    label: "DAYS",    accent: accent)
                        UnitDivider()
                        CountUnit(value: c.hours,   label: "HRS",     accent: accent)
                        UnitDivider()
                        CountUnit(value: c.minutes, label: "MIN",     accent: accent)
                        UnitDivider()
                        CountUnit(value: c.seconds, label: "SEC",     accent: accent)
                    }
                    .padding(.vertical, 14)
                    .padding(.horizontal, 4)
                }

                // ── Progress bar ────────────────────────────────────────────
                if !event.isPast {
                    ProgressBar(event: event, accent: accent)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 14)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 20)
                    .fill(Color.cdBgCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20)
                            .strokeBorder(isSelected ? Color.cdAccent : Color.cdBorder, lineWidth: isSelected ? 2 : 1)
                    )
            )
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .opacity(isSelectMode && !isSelected ? 0.7 : 1.0)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelectMode { onToggleSelect() }
        }
        .contextMenu {
            if !isSelectMode {
                Button { onEdit() }
                    label: { Label("Edit", systemImage: "pencil") }
                Divider()
                // FIX: Call onDelete() directly — parent owns the confirmation dialog.
                Button(role: .destructive) { onDelete() }
                    label: { Label("Delete", systemImage: "trash") }
            }
        }
        .id(tick)   // forces redraw on tick
    }
}

// MARK: - Count Unit Cell

private struct CountUnit: View {
    let value  : Int
    let label  : String
    let accent : Color

    var body: some View {
        VStack(spacing: 3) {
            Text(String(format: "%02d", value))
                .font(.system(size: 28, weight: .bold, design: .monospaced))
                .foregroundColor(.cdTextPrimary)
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: value)

            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .tracking(1.2)
                .foregroundColor(accent.opacity(0.7))
        }
        .frame(maxWidth: .infinity)
    }
}

private struct UnitDivider: View {
    var body: some View {
        Text(":")
            .font(.system(size: 22, weight: .light, design: .monospaced))
            .foregroundColor(Color.cdBorder)
            .padding(.bottom, 14)
    }
}

// MARK: - Progress Bar

private struct ProgressBar: View {
    let event : CountdownEvent
    let accent: Color

    private var progress: Double {
        let total = max(1, event.targetDate.timeIntervalSince(Date() - 365 * 86400))
        let remaining = max(0, event.targetDate.timeIntervalSinceNow)
        let elapsed = total - remaining
        return min(1, max(0, elapsed / total))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.cdBorder)
                    .frame(height: 4)

                RoundedRectangle(cornerRadius: 3)
                    .fill(
                        LinearGradient(
                            colors: [accent.opacity(0.6), accent],
                            startPoint: .leading, endPoint: .trailing
                        )
                    )
                    .frame(width: max(8, geo.size.width * progress), height: 4)
                    .shadow(color: accent.opacity(0.5), radius: 4, x: 0, y: 0)
            }
        }
        .frame(height: 4)
    }
}

// MARK: - Empty State Card

private struct EmptyStateCard: View {
    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Color.cdAccent.opacity(0.10))
                    .frame(width: 64, height: 64)
                Image(systemName: "calendar.badge.clock")
                    .font(.system(size: 26, weight: .light))
                    .foregroundColor(.cdAccent)
            }
            Text("No events yet")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.cdTextPrimary)
            Text("Tap + to add your first countdown")
                .font(.system(size: 13))
                .foregroundColor(.cdTextMuted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(Color.cdBgCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .strokeBorder(Color.cdBorder, lineWidth: 1)
                )
        )
    }
}

// MARK: - Add Event Sheet

private struct AddEventSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onAdd: (CountdownEvent) -> Void

    @State private var title      = ""
    @State private var emoji      = "🎉"
    @State private var targetDate = Date().addingTimeInterval(86400 * 7)
    @State private var accentHex  = CountdownEvent.themeAccent

    private let accentOptions: [(String, String)] = [
        ("theme", "Theme"),
        ("#38BDF8", "Sky"),
        ("#34D399", "Mint"),
        ("#F87171", "Coral"),
        ("#FBBF24", "Amber"),
        ("#60A5FA", "Blue"),
        ("#3B82F6", "Cobalt"),
    ]

    private let emojiOptions = ["🎉","🎂","✈️","🏆","🎓","💍","🎄","🏖️","🚀","🎸","🎯","🔥"]

    var body: some View {
        NavigationView {
            ZStack {
                LibraryBackground().ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {

                        // Preview card (live)
                        if !title.isEmpty {
                            EventCard(
                                event: CountdownEvent(
                                    title: title,
                                    emoji: emoji,
                                    targetDate: targetDate,
                                    accentHex: accentHex
                                ),
                                tick: false,
                                isSelectMode: false,
                                isSelected: false,
                                onEdit: {},
                                onDelete: {},
                                onToggleSelect: {}
                            )
                            .padding(.horizontal, 16)
                            .padding(.vertical, 16)
                            .allowsHitTesting(false)
                        }

                        // ── Form sections ─────────────────────────────────
                        FormSection(title: "EVENT NAME") {
                            HStack {
                                TextField("e.g. Summer Vacation", text: $title)
                                    .foregroundColor(.cdTextPrimary)
                                    .font(.system(size: 15))
                                    .tint(.cdAccent)
                                if !title.isEmpty {
                                    Button { title = "" } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundColor(.cdTextMuted)
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                        }

                        FormSection(title: "ICON") {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    ForEach(emojiOptions, id: \.self) { e in
                                        Button {
                                            withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                                                emoji = e
                                            }
                                        } label: {
                                            Text(e)
                                                .font(.system(size: 22))
                                                .frame(width: 44, height: 44)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 10)
                                                        .fill(emoji == e
                                                              ? cdAccentColor(accentHex).opacity(0.18)
                                                              : Color.cdBgElevated)
                                                        .overlay(
                                                            RoundedRectangle(cornerRadius: 10)
                                                                .strokeBorder(
                                                                    emoji == e
                                                                    ? cdAccentColor(accentHex).opacity(0.5)
                                                                    : Color.cdBorder,
                                                                    lineWidth: 1
                                                                )
                                                        )
                                                )
                                                .scaleEffect(emoji == e ? 1.08 : 1.0)
                                        }
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                            }
                        }

                        FormSection(title: "DATE & TIME") {
                            DatePicker(
                                "",
                                selection: $targetDate,
                                in: Date()...,
                                displayedComponents: [.date, .hourAndMinute]
                            )
                            .labelsHidden()
                            .colorScheme(.dark)
                            .tint(.cdAccent)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                        }

                        FormSection(title: "COLOR") {
                            HStack(spacing: 10) {
                                ForEach(accentOptions, id: \.0) { hex, _ in
                                    Button {
                                        withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                                            accentHex = hex
                                        }
                                    } label: {
                                        ZStack {
                                            Circle()
                                                .fill(cdAccentColor(hex))
                                                .frame(width: 30, height: 30)
                                                .shadow(color: cdAccentColor(hex).opacity(0.5),
                                                        radius: accentHex == hex ? 6 : 0)
                                            if accentHex == hex {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 11, weight: .bold))
                                                    .foregroundColor(.white)
                                            }
                                        }
                                        .scaleEffect(accentHex == hex ? 1.15 : 1.0)
                                    }
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                        }

                        // ── Save button ───────────────────────────────────
                        Button {
                            guard !title.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                            let event = CountdownEvent(
                                title: title.trimmingCharacters(in: .whitespaces),
                                emoji: emoji,
                                targetDate: targetDate,
                                accentHex: accentHex
                            )
                            onAdd(event)
                            dismiss()
                        } label: {
                            Text("Add Countdown")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 15)
                                .background(
                                    RoundedRectangle(cornerRadius: 14)
                                        .fill(title.isEmpty
                                              ? Color.cdBorder
                                              : Color.cdAccent)
                                )
                        }
                        .disabled(title.isEmpty)
                        .padding(.horizontal, 16)
                        .padding(.top, 20)
                        .padding(.bottom, 34)
                    }
                }
            }
            .navigationTitle("New Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(.cdAccent)
                }
            }
        }
        .colorScheme(.dark)
    }
}

// MARK: - Import From Calendar Sheet

private struct ImportFromCalendarSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onAdd: (CountdownEvent) -> Void

    private enum AccessState { case checking, denied, granted }

    @State private var accessState    : AccessState = .checking
    @State private var calendarEvents : [EKEvent] = []
    @State private var selectedEvent  : EKEvent? = nil
    @State private var showCustomize  = false
    @State private var showImportAllConfirm = false

    var body: some View {
        NavigationView {
            ZStack {
                LibraryBackground().ignoresSafeArea()

                switch accessState {
                case .checking:
                    ProgressView()
                        .tint(.cdAccent)

                case .denied:
                    CalendarAccessDeniedView()

                case .granted:
                    if calendarEvents.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "calendar")
                                .font(.system(size: 30, weight: .light))
                                .foregroundColor(.cdTextMuted)
                            Text("No upcoming events found")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(.cdTextSecond)
                        }
                    } else {
                        List(calendarEvents, id: \.eventIdentifier) { event in
                            Button {
                                selectedEvent = event
                                showCustomize = true
                            } label: {
                                CalendarEventRow(event: event)
                            }
                            .listRowBackground(Color.cdBgCard)
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                    }
                }
            }
            .navigationTitle("Import From Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(.cdAccent)
                }
                if accessState == .granted && !calendarEvents.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("Import All") { showImportAllConfirm = true }
                            .foregroundColor(.cdAccent)
                    }
                }
            }
        }
        .colorScheme(.dark)
        .onAppear(perform: loadEvents)
        .sheet(isPresented: $showCustomize) {
            if let selectedEvent {
                CustomizeImportedEventSheet(calendarEvent: selectedEvent) { newEvent in
                    onAdd(newEvent)
                    dismiss()
                }
            }
        }
        .confirmationDialog(
            "Import \(calendarEvents.count) event\(calendarEvents.count == 1 ? "" : "s")?",
            isPresented: $showImportAllConfirm,
            titleVisibility: .visible
        ) {
            Button("Import All") { importAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Each event is added with a 📅 icon, the default color, and its calendar's name as category — edit any of them afterward.")
        }
    }

    private func loadEvents() {
        guard accessState == .checking else { return }
        CalendarImportManager.requestAccess { granted in
            guard granted else {
                accessState = .denied
                return
            }
            calendarEvents = CalendarImportManager.fetchUpcomingEvents()
            accessState = .granted
        }
    }

    /// Adds every listed event with default styling — skips the per-event
    /// customize step. Imported in reverse (furthest date first) so that,
    /// since onAdd inserts each at the front of the list, the soonest event
    /// ends up on top once the loop finishes.
    private func importAll() {
        for event in calendarEvents.reversed() {
            let newEvent = CountdownEvent(
                title: event.title ?? "Untitled Event",
                emoji: "📅",
                targetDate: event.startDate,
                category: event.calendar?.title
            )
            onAdd(newEvent)
        }
        dismiss()
    }
}

// MARK: - Calendar Event Row

private struct CalendarEventRow: View {
    let event: EKEvent

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Color(cgColor: event.calendar?.cgColor ?? UIColor.systemGray.cgColor))
                .frame(width: 10, height: 10)

            VStack(alignment: .leading, spacing: 2) {
                Text(event.title ?? "Untitled Event")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.cdTextPrimary)
                    .lineLimit(1)

                Text(event.startDate.formatted(
                    date: .abbreviated,
                    time: event.isAllDay ? .omitted : .shortened))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(.cdTextMuted)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.cdTextMuted)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Calendar Access Denied View

private struct CalendarAccessDeniedView: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "calendar.badge.exclamationmark")
                .font(.system(size: 30, weight: .light))
                .foregroundColor(.cdTextMuted)

            Text("Calendar Access Needed")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.cdTextPrimary)

            Text("Enable calendar access in Settings to import events as countdowns.")
                .font(.system(size: 13))
                .foregroundColor(.cdTextMuted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Text("Open Settings")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.cdAccent))
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 24)
    }
}

// MARK: - Customize Imported Event Sheet

/// Second step of the calendar-import flow: lets the user confirm the title/date
/// pulled from the picked EKEvent and pick an emoji + accent color, reusing the
/// same form layout as AddEventSheet/EditEventSheet before handing back a
/// regular CountdownEvent.
private struct CustomizeImportedEventSheet: View {
    @Environment(\.dismiss) private var dismiss
    let calendarEvent: EKEvent
    let onAdd: (CountdownEvent) -> Void

    @State private var title      : String
    @State private var emoji      = "📅"
    @State private var targetDate : Date
    @State private var accentHex  = CountdownEvent.themeAccent
    @State private var category   : String

    init(calendarEvent: EKEvent, onAdd: @escaping (CountdownEvent) -> Void) {
        self.calendarEvent = calendarEvent
        self.onAdd = onAdd
        _title      = State(initialValue: calendarEvent.title ?? "")
        _targetDate = State(initialValue: calendarEvent.startDate)
        _category   = State(initialValue: calendarEvent.calendar?.title ?? "")
    }

    private let accentOptions: [(String, String)] = [
        ("theme", "Theme"),
        ("#38BDF8", "Sky"),
        ("#34D399", "Mint"),
        ("#F87171", "Coral"),
        ("#FBBF24", "Amber"),
        ("#60A5FA", "Blue"),
        ("#3B82F6", "Cobalt"),
    ]

    private let emojiOptions = ["📅","🎉","🎂","✈️","🏆","🎓","💍","🎄","🏖️","🚀","🎸","🎯","🔥"]

    var body: some View {
        NavigationView {
            ZStack {
                LibraryBackground().ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {

                        if !title.isEmpty {
                            EventCard(
                                event: CountdownEvent(
                                    title: title,
                                    emoji: emoji,
                                    targetDate: targetDate,
                                    accentHex: accentHex,
                                    category: category.trimmingCharacters(in: .whitespaces).isEmpty ? nil : category.trimmingCharacters(in: .whitespaces)
                                ),
                                tick: false,
                                isSelectMode: false,
                                isSelected: false,
                                onEdit: {},
                                onDelete: {},
                                onToggleSelect: {}
                            )
                            .padding(.horizontal, 16)
                            .padding(.vertical, 16)
                            .allowsHitTesting(false)
                        }

                        FormSection(title: "IMPORTED FROM") {
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(Color(cgColor: calendarEvent.calendar?.cgColor ?? UIColor.systemGray.cgColor))
                                    .frame(width: 10, height: 10)
                                Text(calendarEvent.calendar?.title ?? "Calendar")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(.cdTextSecond)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                        }

                        FormSection(title: "CATEGORY") {
                            HStack {
                                TextField("e.g. Work, Family", text: $category)
                                    .foregroundColor(.cdTextPrimary)
                                    .font(.system(size: 15))
                                    .tint(.cdAccent)
                                if !category.isEmpty {
                                    Button { category = "" } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundColor(.cdTextMuted)
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                        }

                        FormSection(title: "EVENT NAME") {
                            HStack {
                                TextField("Event name", text: $title)
                                    .foregroundColor(.cdTextPrimary)
                                    .font(.system(size: 15))
                                    .tint(.cdAccent)
                                if !title.isEmpty {
                                    Button { title = "" } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundColor(.cdTextMuted)
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                        }

                        FormSection(title: "ICON") {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    ForEach(emojiOptions, id: \.self) { e in
                                        Button {
                                            withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                                                emoji = e
                                            }
                                        } label: {
                                            Text(e)
                                                .font(.system(size: 22))
                                                .frame(width: 44, height: 44)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 10)
                                                        .fill(emoji == e
                                                              ? cdAccentColor(accentHex).opacity(0.18)
                                                              : Color.cdBgElevated)
                                                        .overlay(
                                                            RoundedRectangle(cornerRadius: 10)
                                                                .strokeBorder(
                                                                    emoji == e
                                                                    ? cdAccentColor(accentHex).opacity(0.5)
                                                                    : Color.cdBorder,
                                                                    lineWidth: 1
                                                                )
                                                        )
                                                )
                                                .scaleEffect(emoji == e ? 1.08 : 1.0)
                                        }
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                            }
                        }

                        FormSection(title: "DATE & TIME") {
                            DatePicker(
                                "",
                                selection: $targetDate,
                                displayedComponents: [.date, .hourAndMinute]
                            )
                            .labelsHidden()
                            .colorScheme(.dark)
                            .tint(.cdAccent)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                        }

                        FormSection(title: "COLOR") {
                            HStack(spacing: 10) {
                                ForEach(accentOptions, id: \.0) { hex, _ in
                                    Button {
                                        withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                                            accentHex = hex
                                        }
                                    } label: {
                                        ZStack {
                                            Circle()
                                                .fill(cdAccentColor(hex))
                                                .frame(width: 30, height: 30)
                                                .shadow(color: cdAccentColor(hex).opacity(0.5),
                                                        radius: accentHex == hex ? 6 : 0)
                                            if accentHex == hex {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 11, weight: .bold))
                                                    .foregroundColor(.white)
                                            }
                                        }
                                        .scaleEffect(accentHex == hex ? 1.15 : 1.0)
                                    }
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                        }

                        // ── Save button ───────────────────────────────────
                        Button {
                            guard !title.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                            let event = CountdownEvent(
                                title: title.trimmingCharacters(in: .whitespaces),
                                emoji: emoji,
                                targetDate: targetDate,
                                accentHex: accentHex,
                                category: category.trimmingCharacters(in: .whitespaces).isEmpty ? nil : category.trimmingCharacters(in: .whitespaces)
                            )
                            onAdd(event)
                        } label: {
                            Text("Add Countdown")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 15)
                                .background(
                                    RoundedRectangle(cornerRadius: 14)
                                        .fill(title.isEmpty
                                              ? Color.cdBorder
                                              : Color.cdAccent)
                                )
                        }
                        .disabled(title.isEmpty)
                        .padding(.horizontal, 16)
                        .padding(.top, 20)
                        .padding(.bottom, 34)
                    }
                }
            }
            .navigationTitle("Customize")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(.cdAccent)
                }
            }
        }
        .colorScheme(.dark)
    }
}

// MARK: - Edit Event Sheet

private struct EditEventSheet: View {
    @Environment(\.dismiss) private var dismiss
    let event  : CountdownEvent
    let onSave : (CountdownEvent) -> Void

    @State private var title      : String
    @State private var emoji      : String
    @State private var targetDate : Date
    @State private var accentHex  : String
    @State private var category   : String

    init(event: CountdownEvent, onSave: @escaping (CountdownEvent) -> Void) {
        self.event  = event
        self.onSave = onSave
        _title      = State(initialValue: event.title)
        _emoji      = State(initialValue: event.emoji)
        _targetDate = State(initialValue: event.targetDate)
        _accentHex  = State(initialValue: event.accentHex)
        _category   = State(initialValue: event.category ?? "")
    }

    private let accentOptions: [(String, String)] = [
        ("theme", "Theme"),
        ("#38BDF8", "Sky"),
        ("#34D399", "Mint"),
        ("#F87171", "Coral"),
        ("#FBBF24", "Amber"),
        ("#60A5FA", "Blue"),
        ("#3B82F6", "Cobalt"),
    ]

    private let emojiOptions = ["🎉","🎂","✈️","🏆","🎓","💍","🎄","🏖️","🚀","🎸","🎯","🔥"]

    var body: some View {
        NavigationView {
            ZStack {
                LibraryBackground().ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {

                        // Live preview card
                        EventCard(
                            event: CountdownEvent(
                                id: event.id,
                                title: title.isEmpty ? event.title : title,
                                emoji: emoji,
                                targetDate: targetDate,
                                accentHex: accentHex,
                                category: category.trimmingCharacters(in: .whitespaces).isEmpty ? nil : category.trimmingCharacters(in: .whitespaces)
                            ),
                            tick: false,
                            isSelectMode: false,
                            isSelected: false,
                            onEdit: {},
                            onDelete: {},
                            onToggleSelect: {}
                        )
                        .padding(.horizontal, 16)
                        .padding(.vertical, 16)
                        .allowsHitTesting(false)

                        // ── Form sections ───────────────────────────────────
                        FormSection(title: "EVENT NAME") {
                            HStack {
                                TextField("e.g. Summer Vacation", text: $title)
                                    .foregroundColor(.cdTextPrimary)
                                    .font(.system(size: 15))
                                    .tint(.cdAccent)
                                if !title.isEmpty {
                                    Button { title = "" } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundColor(.cdTextMuted)
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                        }

                        FormSection(title: "ICON") {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    ForEach(emojiOptions, id: \.self) { e in
                                        Button {
                                            withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                                                emoji = e
                                            }
                                        } label: {
                                            Text(e)
                                                .font(.system(size: 22))
                                                .frame(width: 44, height: 44)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 10)
                                                        .fill(emoji == e
                                                              ? cdAccentColor(accentHex).opacity(0.18)
                                                              : Color.cdBgElevated)
                                                        .overlay(
                                                            RoundedRectangle(cornerRadius: 10)
                                                                .strokeBorder(
                                                                    emoji == e
                                                                    ? cdAccentColor(accentHex).opacity(0.5)
                                                                    : Color.cdBorder,
                                                                    lineWidth: 1
                                                                )
                                                        )
                                                )
                                                .scaleEffect(emoji == e ? 1.08 : 1.0)
                                        }
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                            }
                        }

                        FormSection(title: "CATEGORY") {
                            HStack {
                                TextField("e.g. Work, Family", text: $category)
                                    .foregroundColor(.cdTextPrimary)
                                    .font(.system(size: 15))
                                    .tint(.cdAccent)
                                if !category.isEmpty {
                                    Button { category = "" } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundColor(.cdTextMuted)
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                        }

                        FormSection(title: "DATE & TIME") {
                            DatePicker(
                                "",
                                selection: $targetDate,
                                displayedComponents: [.date, .hourAndMinute]
                            )
                            .labelsHidden()
                            .colorScheme(.dark)
                            .tint(.cdAccent)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                        }

                        FormSection(title: "COLOR") {
                            HStack(spacing: 10) {
                                ForEach(accentOptions, id: \.0) { hex, _ in
                                    Button {
                                        withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                                            accentHex = hex
                                        }
                                    } label: {
                                        ZStack {
                                            Circle()
                                                .fill(cdAccentColor(hex))
                                                .frame(width: 30, height: 30)
                                                .shadow(color: cdAccentColor(hex).opacity(0.5),
                                                        radius: accentHex == hex ? 6 : 0)
                                            if accentHex == hex {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 11, weight: .bold))
                                                    .foregroundColor(.white)
                                            }
                                        }
                                        .scaleEffect(accentHex == hex ? 1.15 : 1.0)
                                    }
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                        }

                        // ── Save button ─────────────────────────────────────
                        Button {
                            guard !title.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                            let updated = CountdownEvent(
                                id: event.id,
                                title: title.trimmingCharacters(in: .whitespaces),
                                emoji: emoji,
                                targetDate: targetDate,
                                accentHex: accentHex,
                                category: category.trimmingCharacters(in: .whitespaces).isEmpty ? nil : category.trimmingCharacters(in: .whitespaces)
                            )
                            onSave(updated)
                            dismiss()
                        } label: {
                            Text("Save Changes")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 15)
                                .background(
                                    RoundedRectangle(cornerRadius: 14)
                                        .fill(title.isEmpty
                                              ? Color.cdBorder
                                              : Color.cdAccent)
                                )
                        }
                        .disabled(title.isEmpty)
                        .padding(.horizontal, 16)
                        .padding(.top, 20)
                        .padding(.bottom, 34)
                    }
                }
            }
            .navigationTitle("Edit Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(.cdAccent)
                }
            }
        }
        .colorScheme(.dark)
    }
}

// MARK: - Form Section Helper

private struct FormSection<Content: View>: View {
    let title  : String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.8)
                .foregroundColor(.cdTextMuted)
                .padding(.horizontal, 16)
                .padding(.top, 20)
                .padding(.bottom, 6)

            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.cdBgCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(Color.cdBorder, lineWidth: 1)
                    )
                content
            }
            .padding(.horizontal, 16)
        }
    }
}
