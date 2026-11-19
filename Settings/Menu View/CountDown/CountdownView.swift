//
//  CountdownView.swift
//  Grim
//
//  Countdowns, part 3 of 4: the main screen.
//
//   • Header: today's date, title, upcoming / done summary, back + add buttons
//   • "Next up" hero: the soonest countdown with live D·H·M·S and a progress line
//   • Upcoming · Past · All switch
//   • Timeline grouped by month: date column, icon, title, live remaining-time pill
//   • Select mode (multi-delete), Delete All, Import From Calendar, edit / delete per row
//
//  Only the live numbers tick (TimelineView); the list itself refreshes every 30 s
//  so events that reach zero move to Past on their own.
//

import SwiftUI

struct CountdownView: View {

    @Environment(\.dismiss) private var dismiss
    @Environment(\.streamBottomInset) private var bottomInset

    @State private var events: [CountdownEvent] = CountdownStore.load()
    @State private var now = Date()
    @AppStorage("cdFilter") private var filterRaw = CDFilter.upcoming.rawValue

    @State private var editor: CDEditorRoute?
    @State private var showImportCalendar = false
    @State private var eventToDelete: CountdownEvent?

    @State private var isSelectMode = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var showDeleteSelectedConfirm = false
    @State private var showWipeAllConfirm = false
    @State private var appeared = false

    private let refresh = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    // MARK: Derived

    private var filter: CDFilter { CDFilter(rawValue: filterRaw) ?? .upcoming }

    private var upcoming: [CountdownEvent] {
        events.filter { $0.targetDate >= now }.sorted { $0.targetDate < $1.targetDate }
    }
    private var past: [CountdownEvent] {
        events.filter { $0.targetDate < now }.sorted { $0.targetDate > $1.targetDate }
    }
    private var nextUp: CountdownEvent? { upcoming.first }

    private var listed: [CountdownEvent] {
        switch filter {
        case .upcoming: return upcoming
        case .past:     return past
        case .all:      return upcoming + past
        }
    }

    /// Month buckets in display order ("December 2026" → events).
    private var monthGroups: [(key: String, events: [CountdownEvent])] {
        var order: [String] = []
        var map: [String: [CountdownEvent]] = [:]
        for e in listed {
            let key = e.targetDate.formatted(.dateTime.month(.wide).year())
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(e)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    private var existingCategories: [String] {
        Array(Set(events.compactMap(\.trimmedCategory))).sorted()
    }

    // MARK: Body

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                topBar
                header

                if let next = nextUp, !isSelectMode {
                    heroCard(next)
                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                }

                if !events.isEmpty {
                    CDSegmented(selection: $filterRaw, options: [
                        (CDFilter.upcoming.rawValue, "Upcoming", upcoming.count),
                        (CDFilter.past.rawValue, "Past", past.count),
                        (CDFilter.all.rawValue, "All", nil),
                    ])
                }

                if events.isEmpty {
                    emptyState(first: true)
                } else if listed.isEmpty {
                    emptyState(first: false)
                } else {
                    timeline
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .animation(.spring(response: 0.42, dampingFraction: 0.86), value: filterRaw)
            .animation(.spring(response: 0.42, dampingFraction: 0.86), value: isSelectMode)
            .animation(.spring(response: 0.42, dampingFraction: 0.86), value: events)
        }
        .background(CDStyle.background.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if isSelectMode { selectionBar }
                Color.clear.frame(height: bottomInset)
            }
        }
        .preferredColorScheme(.dark)
        .tint(CDStyle.accent)
        .sheet(item: $editor) { route in
            CountdownEditorSheet(mode: route.mode, existingCategories: existingCategories) { saved in
                switch route.mode {
                case .add: add(saved)
                default:   update(saved)
                }
            }
        }
        .sheet(isPresented: $showImportCalendar) {
            // Notifications are scheduled once, capped to the soonest, when this sheet closes:
            // "Import All" can add hundreds at once and iOS only keeps 64.
            ImportFromCalendarSheet(existingCategories: existingCategories) { newEvent in
                events.insert(newEvent, at: 0)
                CountdownStore.save(events)
            }
        }
        .onChange(of: showImportCalendar) { _, isShowing in
            if !isShowing { NotificationManager.rescheduleAll(events) }
        }
        // Dialogs live here (not on the rows) so a row leaving the list can't tear one down mid-action.
        .confirmationDialog(
            "Delete \"\(eventToDelete?.title ?? "")\"?",
            isPresented: Binding(get: { eventToDelete != nil }, set: { if !$0 { eventToDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let e = eventToDelete { delete(e) }
                eventToDelete = nil
            }
            Button("Cancel", role: .cancel) { eventToDelete = nil }
        }
        .confirmationDialog(
            "Delete \(selectedIDs.count) countdown\(selectedIDs.count == 1 ? "" : "s")?",
            isPresented: $showDeleteSelectedConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { deleteSelected() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Delete all \(events.count) countdowns? This cannot be undone.",
            isPresented: $showWipeAllConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete All", role: .destructive) { wipeAll() }
            Button("Cancel", role: .cancel) {}
        }
        .onReceive(refresh) { date in
            now = date
            rollRepeating()
        }
        .onAppear {
            now = Date()
            rollRepeating()
            appeared = true
            CountdownStore.syncThemeToWidget()      // widget "Theme" colour follows the current Accent Theme
            // Reschedule only after the permission answer is known.
            NotificationManager.requestPermission { granted in
                if granted { NotificationManager.rescheduleAll(events) }
            }
        }
    }

    // MARK: Top bar + header

    private var topBar: some View {
        HStack(spacing: 10) {
            if isSelectMode {
                Button("Cancel") { exitSelect() }
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(CDStyle.textSecondary)
            } else {
                Button { dismiss() } label: { CDCircleButton(symbol: "chevron.left") }
                    .buttonStyle(CDPressStyle(scale: 0.9))
                    .accessibilityLabel("Back")
            }

            Spacer()

            if isSelectMode {
                Button(selectedIDs.count == listed.count ? "None" : "All") {
                    UISelectionFeedbackGenerator().selectionChanged()
                    selectedIDs = selectedIDs.count == listed.count ? [] : Set(listed.map(\.id))
                }
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(CDStyle.textPrimary)
            } else {
                if !events.isEmpty {
                    Menu {
                        Button { withAnimation { isSelectMode = true } } label: {
                            Label("Select", systemImage: "checkmark.circle")
                        }
                        Button { showImportCalendar = true } label: {
                            Label("Import From Calendar", systemImage: "calendar.badge.plus")
                        }
                        Divider()
                        Button(role: .destructive) { showWipeAllConfirm = true } label: {
                            Label("Delete All", systemImage: "trash")
                        }
                    } label: {
                        CDCircleButton(symbol: "ellipsis")
                    }
                }
                Menu {
                    Button { editor = CDEditorRoute(mode: .add) } label: {
                        Label("New Countdown", systemImage: "plus")
                    }
                    Button { showImportCalendar = true } label: {
                        Label("Import From Calendar", systemImage: "calendar.badge.plus")
                    }
                } label: {
                    CDCircleButton(symbol: "plus")
                } primaryAction: {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    editor = CDEditorRoute(mode: .add)
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(now.formatted(.dateTime.weekday(.wide).day().month(.wide)).uppercased())
                .font(CDStyle.eyebrow)
                .tracking(1.6)
                .foregroundColor(CDStyle.textTertiary)
            Text(isSelectMode ? (selectedIDs.isEmpty ? "Select" : "\(selectedIDs.count) Selected") : "Countdowns")
                .font(.system(size: 36, weight: .bold))
                .foregroundColor(CDStyle.textPrimary)
                .contentTransition(.numericText())
            if !events.isEmpty && !isSelectMode {
                Text(summaryLine)
                    .font(.system(size: 14))
                    .foregroundColor(CDStyle.textSecondary)
            }
        }
    }

    private var summaryLine: String {
        var parts = ["\(upcoming.count) upcoming"]
        if !past.isEmpty { parts.append("\(past.count) done") }
        if let next = nextUp {
            let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now),
                                                       to: Calendar.current.startOfDay(for: next.targetDate)).day ?? 0
            parts.append(days == 0 ? "next one today" : days == 1 ? "next one tomorrow" : "next in \(days) days")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Hero

    private func heroCard(_ e: CountdownEvent) -> some View {
        let accent = e.accentColor
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            editor = CDEditorRoute(mode: .edit(e))
        } label: {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    CDIconTile(raw: e.emoji, accent: accent, side: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("NEXT UP")
                            .font(CDStyle.eyebrow)
                            .tracking(1.4)
                            .foregroundColor(accent)
                        Text(e.title)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(CDStyle.textPrimary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 6) {
                        if let cat = e.trimmedCategory { categoryTag(cat) }
                        if let rep = e.repeatLabel {
                            Label(rep, systemImage: "repeat")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(CDStyle.textTertiary)
                                .lineLimit(1)
                        }
                    }
                }

                CDLiveDigits(event: e, size: 34)

                VStack(alignment: .leading, spacing: 10) {
                    if let p = e.progress(now: now) {
                        CDProgressLine(fraction: p, accent: accent)
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "calendar")
                        Text(e.targetDate.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if let p = e.progress(now: now) {
                            Text("\(Int(p * 100))% of the wait")
                        } else {
                            Text(e.targetDate, style: .relative)
                                .multilineTextAlignment(.trailing)
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(CDStyle.textTertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .cdCard()
        }
        .buttonStyle(CDPressStyle(scale: 0.985))
        .contextMenu { rowMenu(e) }
    }

    // MARK: Timeline

    private var timeline: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(Array(monthGroups.enumerated()), id: \.element.key) { gi, group in
                VStack(alignment: .leading, spacing: 8) {
                    CDSectionHeader(title: group.key,
                                    trailing: "\(group.events.count)")
                    VStack(spacing: 0) {
                        ForEach(Array(group.events.enumerated()), id: \.element.id) { i, e in
                            row(e)
                                .opacity(appeared ? 1 : 0)
                                .offset(y: appeared ? 0 : 10)
                                .animation(.spring(response: 0.5, dampingFraction: 0.88)
                                    .delay(Double(min(gi * 3 + i, 12)) * 0.03), value: appeared)
                            if i < group.events.count - 1 {
                                Rectangle().fill(CDStyle.hairline).frame(height: 1).padding(.leading, 74)
                            }
                        }
                    }
                    .cdCard(radius: CDStyle.rowRadius)
                }
            }
        }
    }

    private func row(_ e: CountdownEvent) -> some View {
        let accent = e.accentColor
        let selected = selectedIDs.contains(e.id)
        return Button {
            if isSelectMode {
                UISelectionFeedbackGenerator().selectionChanged()
                if selected { selectedIDs.remove(e.id) } else { selectedIDs.insert(e.id) }
            } else {
                editor = CDEditorRoute(mode: .edit(e))
            }
        } label: {
            HStack(spacing: 14) {
                // Date column (or selection check)
                ZStack {
                    if isSelectMode {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22, weight: .regular))
                            .foregroundColor(selected ? CDStyle.accent : CDStyle.textTertiary)
                            .transition(.scale.combined(with: .opacity))
                    } else {
                        VStack(spacing: 0) {
                            Text(e.targetDate.formatted(.dateTime.day()))
                                .font(CDStyle.numerals(24))
                                .foregroundColor(e.isPast ? CDStyle.textTertiary : CDStyle.textPrimary)
                            Text(e.targetDate.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                                .font(.system(size: 10, weight: .semibold))
                                .tracking(0.8)
                                .foregroundColor(CDStyle.textTertiary)
                        }
                        .transition(.opacity)
                    }
                }
                .frame(width: 44)

                CDIconTile(raw: e.emoji, accent: accent, side: 36)
                    .opacity(e.isPast ? 0.6 : 1)

                VStack(alignment: .leading, spacing: 3) {
                    Text(e.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(e.isPast ? CDStyle.textSecondary : CDStyle.textPrimary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(e.targetDate.formatted(.dateTime.hour().minute()))
                        if e.repeats {
                            Image(systemName: "repeat")
                                .font(.system(size: 10, weight: .semibold))
                                .accessibilityLabel(e.repeatLabel ?? "Repeats")
                        }
                        if let cat = e.trimmedCategory {
                            Text("·")
                            Text(cat).lineLimit(1)
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundColor(CDStyle.textTertiary)
                }

                Spacer(minLength: 6)

                CDCountdownPill(event: e, accent: accent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(selected ? CDStyle.accent.opacity(0.08) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(CDPressStyle(scale: 0.99))
        .contextMenu { if !isSelectMode { rowMenu(e) } }
    }

    @ViewBuilder
    private func rowMenu(_ e: CountdownEvent) -> some View {
        Button { editor = CDEditorRoute(mode: .edit(e)) } label: { Label("Edit", systemImage: "pencil") }
        Button { duplicate(e) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
        Button {
            withAnimation { isSelectMode = true; selectedIDs = [e.id] }
        } label: { Label("Select", systemImage: "checkmark.circle") }
        Divider()
        Button(role: .destructive) { eventToDelete = e } label: { Label("Delete", systemImage: "trash") }
    }

    private func categoryTag(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .bold))
            .tracking(0.6)
            .foregroundColor(CDStyle.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().strokeBorder(CDStyle.hairline, lineWidth: 1))
            .lineLimit(1)
    }

    // MARK: Empty state

    private func emptyState(first: Bool) -> some View {
        VStack(spacing: 14) {
            Image(systemName: first ? "hourglass" : (filter == .past ? "checkmark.seal" : "calendar"))
                .font(.system(size: 30, weight: .light))
                .foregroundColor(CDStyle.textSecondary)
                .frame(width: 68, height: 68)
                .background(Circle().fill(CDStyle.surface))
                .overlay(Circle().strokeBorder(CDStyle.hairline, lineWidth: 1))
            Text(first ? "Nothing to count down to yet" : (filter == .past ? "No finished countdowns" : "Nothing coming up"))
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(CDStyle.textPrimary)
            Text(first ? "Add a date you're looking forward to, or bring events in from your calendar."
                       : "Switch the filter above to see your other countdowns.")
                .font(.system(size: 13))
                .foregroundColor(CDStyle.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            if first {
                HStack(spacing: 10) {
                    Button { editor = CDEditorRoute(mode: .add) } label: {
                        Label("New Countdown", systemImage: "plus")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 16).frame(height: 40)
                            .background(Capsule().fill(Color.white))
                    }
                    Button { showImportCalendar = true } label: {
                        Label("Calendar", systemImage: "calendar.badge.plus")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(CDStyle.textPrimary)
                            .padding(.horizontal, 16).frame(height: 40)
                            .background(Capsule().fill(CDStyle.surfaceRaised))
                            .overlay(Capsule().strokeBorder(CDStyle.hairline, lineWidth: 1))
                    }
                }
                .buttonStyle(CDPressStyle())
                .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .cdCard()
    }

    // MARK: Selection bar

    private var selectionBar: some View {
        HStack {
            Text(selectedIDs.isEmpty ? "Tap countdowns to select" : "\(selectedIDs.count) selected")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(CDStyle.textSecondary)
            Spacer()
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                showDeleteSelectedConfirm = true
            } label: {
                Label("Delete", systemImage: "trash")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(selectedIDs.isEmpty ? CDStyle.textTertiary : .white)
                    .padding(.horizontal, 16).frame(height: 38)
                    .background(Capsule().fill(selectedIDs.isEmpty ? CDStyle.surfaceRaised : CDStyle.danger))
            }
            .buttonStyle(CDPressStyle())
            .disabled(selectedIDs.isEmpty)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(CDStyle.hairline, lineWidth: 1))
        .padding(.horizontal, 16).padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: Actions

    private func add(_ e: CountdownEvent) {
        events.insert(e, at: 0)
        CountdownStore.save(events)
        NotificationManager.schedule(for: e)
        rollRepeating()   // a repeating countdown saved with a past date starts its next round now
        if e.isPast && !e.repeats { filterRaw = CDFilter.all.rawValue }
    }

    private func update(_ e: CountdownEvent) {
        NotificationManager.cancel(for: e)
        if let i = events.firstIndex(where: { $0.id == e.id }) { events[i] = e }
        CountdownStore.save(events)
        NotificationManager.schedule(for: e)
        rollRepeating()
    }

    /// Repeating countdowns that just ended jump to their next round (and get a new notification).
    private func rollRepeating() {
        var copy = events
        let moved = CountdownStore.rollRepeating(&copy, now: Date())
        guard !moved.isEmpty else { return }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { events = copy }
        CountdownStore.save(events)
        moved.forEach { NotificationManager.schedule(for: $0) }
    }

    private func duplicate(_ e: CountdownEvent) {
        var copy = e
        copy.id = UUID()
        copy.title = e.title + " (copy)"
        copy.createdAt = Date()
        add(copy)
    }

    private func delete(_ e: CountdownEvent) {
        NotificationManager.cancel(for: e)
        events.removeAll { $0.id == e.id }
        CountdownStore.save(events)
    }

    private func exitSelect() {
        withAnimation { isSelectMode = false }
        selectedIDs.removeAll()
    }

    private func deleteSelected() {
        for e in events where selectedIDs.contains(e.id) { NotificationManager.cancel(for: e) }
        events.removeAll { selectedIDs.contains($0.id) }
        CountdownStore.save(events)
        exitSelect()
    }

    private func wipeAll() {
        events.forEach { NotificationManager.cancel(for: $0) }
        events.removeAll()
        CountdownStore.save(events)
        exitSelect()
    }
}

// MARK: - Filter

enum CDFilter: String {
    case upcoming, past, all
}

// MARK: - Compatibility (older call sites)

extension CountdownView {
    static var appGroup: String { CountdownStore.appGroup }
    static func saveEvents(_ events: [CountdownEvent]) { CountdownStore.save(events) }
    static func loadEvents() -> [CountdownEvent] { CountdownStore.load() }
}
