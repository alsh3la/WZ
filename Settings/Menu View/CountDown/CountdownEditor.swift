//
//  CountdownEditor.swift
//  Grim
//
//  Countdowns, part 4 of 4: sheets.
//    • CountdownEditorSheet    – one editor for New, Edit and "Customize" (from Calendar)
//    • ImportFromCalendarSheet – pick one calendar event, or Import All
//
//  The editor keeps a live preview at the top, quick date chips (Tomorrow, Next week …),
//  category suggestions from your existing countdowns, the icon picker
//  (CountdownIconPicker.swift) and flat colour swatches. Save sits pinned at the bottom.
//

import SwiftUI
import EventKit

// MARK: - Route

enum CDEditorMode {
    case add
    case edit(CountdownEvent)
    case imported(EKEvent)
}

struct CDEditorRoute: Identifiable {
    let id = UUID()
    let mode: CDEditorMode
}

// MARK: - Editor

struct CountdownEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let mode: CDEditorMode
    var existingCategories: [String] = []
    let onSave: (CountdownEvent) -> Void

    @State private var title: String
    @State private var emoji: String
    @State private var targetDate: Date
    @State private var accentHex: String
    @State private var category: String
    /// 0 = doesn't repeat.
    @State private var repeatDays: Int
    @FocusState private var titleFocused: Bool

    init(mode: CDEditorMode, existingCategories: [String] = [], onSave: @escaping (CountdownEvent) -> Void) {
        self.mode = mode
        self.existingCategories = existingCategories
        self.onSave = onSave
        switch mode {
        case .add:
            _title = State(initialValue: "")
            _emoji = State(initialValue: "🎉")
            _targetDate = State(initialValue: Self.defaultDate)
            _accentHex = State(initialValue: CountdownEvent.themeAccent)
            _category = State(initialValue: "")
            _repeatDays = State(initialValue: 0)
        case .edit(let e):
            _title = State(initialValue: e.title)
            _emoji = State(initialValue: e.emoji)
            _targetDate = State(initialValue: e.targetDate)
            _accentHex = State(initialValue: e.accentHex)
            _category = State(initialValue: e.category ?? "")
            _repeatDays = State(initialValue: e.repeatDays ?? 0)
        case .imported(let ek):
            _title = State(initialValue: ek.title ?? "")
            _emoji = State(initialValue: "📅")
            _targetDate = State(initialValue: ek.startDate)
            _accentHex = State(initialValue: CountdownEvent.themeAccent)
            _category = State(initialValue: ek.calendar?.title ?? "")
            _repeatDays = State(initialValue: 0)
        }
    }

    /// A week from now at 09:00.
    private static var defaultDate: Date {
        let cal = Calendar.current
        let base = cal.date(byAdding: .day, value: 7, to: Date()) ?? Date()
        return cal.date(bySettingHour: 9, minute: 0, second: 0, of: base) ?? base
    }

    // MARK: Derived

    private var isAdd: Bool { if case .add = mode { return true }; return false }
    private var isEdit: Bool { if case .edit = mode { return true }; return false }

    private var navTitle: String {
        switch mode {
        case .add: return "New Countdown"
        case .edit: return "Edit Countdown"
        case .imported: return "From Calendar"
        }
    }

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespaces) }
    private var trimmedCategory: String? {
        let c = category.trimmingCharacters(in: .whitespaces)
        return c.isEmpty ? nil : c
    }

    private var draft: CountdownEvent {
        var e = CountdownEvent(title: trimmedTitle.isEmpty ? "Untitled" : trimmedTitle,
                               emoji: emoji, targetDate: targetDate, accentHex: accentHex,
                               category: trimmedCategory, createdAt: Date(),
                               repeatDays: repeatDays > 0 ? repeatDays : nil)
        if case .edit(let original) = mode {
            e.id = original.id
            e.createdAt = original.createdAt ?? Date()
        }
        return e
    }

    private var accent: Color { cdAccentColor(accentHex) }

    // MARK: Body

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    preview

                    CDFormSection(title: "Name") {
                        HStack(spacing: 10) {
                            TextField("What are you counting down to?", text: $title)
                                .font(.system(size: 17, weight: .medium))
                                .foregroundColor(CDStyle.textPrimary)
                                .focused($titleFocused)
                                .submitLabel(.done)
                            if !title.isEmpty {
                                Button { title = "" } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundColor(CDStyle.textTertiary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 15)
                    }

                    whenSection

                    CDFormSection(title: "Icon") {
                        CountdownIconPicker(raw: $emoji, title: title, accent: accent, autoPick: !isEdit)
                    }

                    repeatSection

                    categorySection

                    CDFormSection(title: "Colour") {
                        CDColorSwatches(selection: $accentHex)
                    }

                    if case .imported(let ek) = mode {
                        CDFormSection(title: "Imported From") {
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(Color(cgColor: ek.calendar?.cgColor ?? UIColor.systemGray.cgColor))
                                    .frame(width: 10, height: 10)
                                Text(ek.calendar?.title ?? "Calendar")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(CDStyle.textSecondary)
                                Spacer()
                                Image(systemName: "calendar")
                                    .foregroundColor(CDStyle.textTertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(CDStyle.background.ignoresSafeArea())
            .safeAreaInset(edge: .bottom, spacing: 0) {
                CDPrimaryButton(title: isEdit ? "Save Changes" : "Add Countdown",
                                enabled: !trimmedTitle.isEmpty) { save() }
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 8)
                    .background(CDStyle.background.opacity(0.94).ignoresSafeArea())
            }
            .navigationTitle(navTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(CDStyle.background, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(CDStyle.textSecondary)
                }
            }
            .onAppear { if isAdd { titleFocused = true } }
        }
        .preferredColorScheme(.dark)
        .tint(CDStyle.accent)
        .presentationDragIndicator(.visible)
    }

    // MARK: Preview

    private var preview: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                CDIconTile(raw: emoji, accent: accent, side: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(trimmedTitle.isEmpty ? "Untitled" : trimmedTitle)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(trimmedTitle.isEmpty ? CDStyle.textTertiary : CDStyle.textPrimary)
                        .lineLimit(1)
                    Text(targetDate.formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour().minute()))
                        .font(.system(size: 12))
                        .foregroundColor(CDStyle.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let cat = trimmedCategory {
                    Text(cat.uppercased())
                        .font(.system(size: 9, weight: .bold))
                        .tracking(0.6)
                        .foregroundColor(CDStyle.textSecondary)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().strokeBorder(CDStyle.hairline, lineWidth: 1))
                        .lineLimit(1)
                }
            }
            if targetDate > Date() {
                CDLiveDigits(event: draft, size: 26)
            } else {
                Label("This date has passed", systemImage: "checkmark.circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(CDStyle.done)
            }
        }
        .padding(18)
        .cdCard()
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: accentHex)
    }

    // MARK: When

    private struct Quick: Identifiable {
        let id: String
        let title: String
        let make: (Date) -> Date
    }

    /// Quick picks keep the current time of day and only move the date.
    private var quickPicks: [Quick] {
        let cal = Calendar.current
        func keepTime(_ day: Date) -> Date {
            let t = cal.dateComponents([.hour, .minute], from: targetDate)
            return cal.date(bySettingHour: t.hour ?? 9, minute: t.minute ?? 0, second: 0, of: day) ?? day
        }
        let now = Date()
        return [
            Quick(id: "tomorrow", title: "Tomorrow") { _ in keepTime(cal.date(byAdding: .day, value: 1, to: now) ?? now) },
            Quick(id: "week", title: "Next week") { _ in keepTime(cal.date(byAdding: .day, value: 7, to: now) ?? now) },
            Quick(id: "month", title: "In a month") { _ in keepTime(cal.date(byAdding: .month, value: 1, to: now) ?? now) },
            Quick(id: "year", title: "In a year") { _ in keepTime(cal.date(byAdding: .year, value: 1, to: now) ?? now) },
        ]
    }

    private var whenSection: some View {
        CDFormSection(title: "When") {
            Group {
                if isAdd {
                    DatePicker("Date", selection: $targetDate, in: Date()..., displayedComponents: [.date])
                } else {
                    DatePicker("Date", selection: $targetDate, displayedComponents: [.date])
                }
            }
            .datePickerStyle(.compact)
            .font(.system(size: 15))
            .foregroundColor(CDStyle.textSecondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)

            CDFormDivider()

            DatePicker("Time", selection: $targetDate, displayedComponents: [.hourAndMinute])
                .datePickerStyle(.compact)
                .font(.system(size: 15))
                .foregroundColor(CDStyle.textSecondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)

            CDFormDivider()

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(quickPicks) { q in
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { targetDate = q.make(targetDate) }
                        } label: {
                            Text(q.title)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(CDStyle.textPrimary)
                                .padding(.horizontal, 12).frame(height: 32)
                                .background(Capsule().fill(CDStyle.surfaceRaised))
                                .overlay(Capsule().strokeBorder(CDStyle.hairline, lineWidth: 1))
                        }
                        .buttonStyle(CDPressStyle(scale: 0.94))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
    }

    // MARK: Repeat

    private static let repeatPresets: [Int] = [1, 7, 14, 30, 365]

    private var repeatsBinding: Binding<Bool> {
        Binding(get: { repeatDays > 0 },
                set: { on in
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) { repeatDays = on ? 7 : 0 }
                })
    }

    private var repeatSection: some View {
        CDFormSection(title: "Repeat",
                      footer: repeatDays > 0
                        ? "When it reaches zero it starts again \(repeatDays == 1 ? "1 day" : "\(repeatDays) days") later, at the same time."
                        : "Off: the countdown ends and moves to Past.") {
            Toggle(isOn: repeatsBinding) {
                HStack(spacing: 10) {
                    Image(systemName: "repeat")
                        .font(.system(size: 14))
                        .foregroundColor(CDStyle.textTertiary)
                    Text("Repeat after it ends")
                        .font(.system(size: 15))
                        .foregroundColor(CDStyle.textPrimary)
                }
            }
            .tint(accent)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)

            if repeatDays > 0 {
                CDFormDivider()

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Every")
                            .font(.system(size: 12))
                            .foregroundColor(CDStyle.textTertiary)
                        Text(repeatDays == 1 ? "1 day" : "\(repeatDays) days")
                            .font(CDStyle.numerals(22))
                            .foregroundColor(CDStyle.textPrimary)
                            .contentTransition(.numericText())
                            .animation(.smooth(duration: 0.25), value: repeatDays)
                    }
                    Spacer()
                    Stepper("", value: $repeatDays, in: 1...3650)
                        .labelsHidden()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .transition(.opacity.combined(with: .move(edge: .top)))

                CDFormDivider()

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Self.repeatPresets, id: \.self) { n in
                            let on = repeatDays == n
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { repeatDays = n }
                            } label: {
                                Text(CountdownEvent.repeatLabel(n) ?? "")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(on ? .black : CDStyle.textPrimary)
                                    .padding(.horizontal, 12).frame(height: 32)
                                    .background(Capsule().fill(on ? Color.white : CDStyle.surfaceRaised))
                                    .overlay(Capsule().strokeBorder(on ? .clear : CDStyle.hairline, lineWidth: 1))
                            }
                            .buttonStyle(CDPressStyle(scale: 0.94))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .transition(.opacity)

                if let next = nextRoundDate {
                    CDFormDivider()
                    HStack {
                        Text("Then")
                            .foregroundColor(CDStyle.textTertiary)
                        Spacer()
                        Text(next.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year().hour().minute()))
                            .foregroundColor(CDStyle.textSecondary)
                    }
                    .font(.system(size: 13))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
        }
    }

    /// The occurrence after the one being edited (shown as "Then …").
    private var nextRoundDate: Date? {
        guard repeatDays > 0 else { return nil }
        return Calendar.current.date(byAdding: .day, value: repeatDays, to: targetDate)
    }

    // MARK: Category

    private var categorySuggestions: [String] {
        let defaults = ["Personal", "Work", "Family", "Travel", "Holiday"]
        let all = existingCategories + defaults.filter { d in
            !existingCategories.contains { $0.caseInsensitiveCompare(d) == .orderedSame }
        }
        return all.filter { $0.caseInsensitiveCompare(category.trimmingCharacters(in: .whitespaces)) != .orderedSame }
    }

    private var categorySection: some View {
        CDFormSection(title: "Category", footer: "Optional. Shown as a small tag on the countdown.") {
            HStack(spacing: 10) {
                Image(systemName: "tag")
                    .font(.system(size: 14))
                    .foregroundColor(CDStyle.textTertiary)
                TextField("None", text: $category)
                    .font(.system(size: 15))
                    .foregroundColor(CDStyle.textPrimary)
                    .textInputAutocapitalization(.words)
                if !category.isEmpty {
                    Button { category = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(CDStyle.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            if !categorySuggestions.isEmpty {
                CDFormDivider()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(categorySuggestions, id: \.self) { c in
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                category = c
                            } label: {
                                Text(c)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(CDStyle.textSecondary)
                                    .padding(.horizontal, 12).frame(height: 30)
                                    .background(Capsule().strokeBorder(CDStyle.hairline, lineWidth: 1))
                            }
                            .buttonStyle(CDPressStyle(scale: 0.94))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    // MARK: Save

    private func save() {
        guard !trimmedTitle.isEmpty else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onSave(draft)
        dismiss()
    }
}

// MARK: - Import From Calendar

struct ImportFromCalendarSheet: View {
    @Environment(\.dismiss) private var dismiss
    var existingCategories: [String] = []
    let onAdd: (CountdownEvent) -> Void

    private enum AccessState { case checking, denied, granted }

    @State private var accessState: AccessState = .checking
    @State private var calendarEvents: [EKEvent] = []
    @State private var customizeRoute: CDEditorRoute?
    @State private var showImportAllConfirm = false
    @State private var query = ""

    private var shown: [EKEvent] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return calendarEvents }
        return calendarEvents.filter {
            ($0.title ?? "").localizedCaseInsensitiveContains(q)
                || ($0.calendar?.title ?? "").localizedCaseInsensitiveContains(q)
        }
    }

    /// Grouped by month, soonest first.
    private var groups: [(key: String, events: [EKEvent])] {
        var order: [String] = []
        var map: [String: [EKEvent]] = [:]
        for e in shown {
            let key = e.startDate.formatted(.dateTime.month(.wide).year())
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(e)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            Group {
                switch accessState {
                case .checking:
                    ProgressView().tint(CDStyle.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .denied:
                    accessDenied
                case .granted:
                    if calendarEvents.isEmpty {
                        placeholder(symbol: "calendar", title: "No upcoming events",
                                    detail: "Nothing on your calendars in the next 12 months.")
                    } else {
                        list
                    }
                }
            }
            .background(CDStyle.background.ignoresSafeArea())
            .navigationTitle("Import From Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(CDStyle.background, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }.foregroundColor(CDStyle.textSecondary)
                }
                if accessState == .granted && !calendarEvents.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Import All") { showImportAllConfirm = true }
                            .fontWeight(.semibold)
                            .foregroundColor(CDStyle.textPrimary)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(CDStyle.accent)
        .onAppear(perform: loadEvents)
        .sheet(item: $customizeRoute) { route in
            CountdownEditorSheet(mode: route.mode, existingCategories: existingCategories) { newEvent in
                onAdd(newEvent)
                dismiss()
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
            Text("Each event is added with a 📅 icon, the theme colour, and its calendar's name as category. You can edit any of them afterward.")
        }
    }

    private var list: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(CDStyle.textTertiary)
                    TextField("Search events", text: $query)
                        .foregroundColor(CDStyle.textPrimary)
                        .autocorrectionDisabled()
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundColor(CDStyle.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .cdCard(radius: 14)

                if groups.isEmpty {
                    placeholder(symbol: "magnifyingglass", title: "No matches", detail: "Try another word.")
                        .padding(.top, 30)
                }

                ForEach(groups, id: \.key) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        CDSectionHeader(title: group.key, trailing: "\(group.events.count)")
                        VStack(spacing: 0) {
                            ForEach(Array(group.events.enumerated()), id: \.offset) { i, ek in
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    customizeRoute = CDEditorRoute(mode: .imported(ek))
                                } label: {
                                    CalendarEventRow(event: ek)
                                }
                                .buttonStyle(CDPressStyle(scale: 0.99))
                                if i < group.events.count - 1 {
                                    Rectangle().fill(CDStyle.hairline).frame(height: 1).padding(.leading, 74)
                                }
                            }
                        }
                        .cdCard(radius: CDStyle.rowRadius)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var accessDenied: some View {
        VStack(spacing: 16) {
            placeholder(symbol: "calendar.badge.exclamationmark", title: "Calendar access needed",
                        detail: "Allow calendar access in Settings to bring events in as countdowns.")
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            } label: {
                Text("Open Settings")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 20).frame(height: 40)
                    .background(Capsule().fill(Color.white))
            }
            .buttonStyle(CDPressStyle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func placeholder(symbol: String, title: String, detail: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .light))
                .foregroundColor(CDStyle.textSecondary)
                .frame(width: 64, height: 64)
                .background(Circle().fill(CDStyle.surface))
                .overlay(Circle().strokeBorder(CDStyle.hairline, lineWidth: 1))
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(CDStyle.textPrimary)
            Text(detail)
                .font(.system(size: 13))
                .foregroundColor(CDStyle.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func loadEvents() {
        guard accessState == .checking else { return }
        CalendarImportManager.requestAccess { granted in
            guard granted else { accessState = .denied; return }
            calendarEvents = CalendarImportManager.fetchUpcomingEvents()
            accessState = .granted
        }
    }

    /// Adds every listed event with default styling. Imported furthest-first so that,
    /// since onAdd inserts each at the front, the soonest event ends up on top.
    private func importAll() {
        for ek in calendarEvents.reversed() {
            onAdd(CountdownEvent(title: ek.title ?? "Untitled Event",
                                 emoji: "📅",
                                 targetDate: ek.startDate,
                                 category: ek.calendar?.title,
                                 createdAt: Date()))
        }
        dismiss()
    }
}

// MARK: - Calendar row

private struct CalendarEventRow: View {
    let event: EKEvent

    private var calendarColor: Color {
        Color(cgColor: event.calendar?.cgColor ?? UIColor.systemGray.cgColor)
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(spacing: 0) {
                Text(event.startDate.formatted(.dateTime.day()))
                    .font(CDStyle.numerals(22))
                    .foregroundColor(CDStyle.textPrimary)
                Text(event.startDate.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.8)
                    .foregroundColor(CDStyle.textTertiary)
            }
            .frame(width: 44)

            RoundedRectangle(cornerRadius: 2)
                .fill(calendarColor)
                .frame(width: 3, height: 32)

            VStack(alignment: .leading, spacing: 3) {
                Text(event.title ?? "Untitled Event")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(CDStyle.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(event.isAllDay ? "All day" : event.startDate.formatted(.dateTime.hour().minute()))
                    if let cal = event.calendar?.title {
                        Text("·")
                        Text(cal).lineLimit(1)
                    }
                }
                .font(.system(size: 12))
                .foregroundColor(CDStyle.textTertiary)
            }

            Spacer(minLength: 6)

            Image(systemName: "plus.circle")
                .font(.system(size: 18, weight: .regular))
                .foregroundColor(CDStyle.textSecondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}
