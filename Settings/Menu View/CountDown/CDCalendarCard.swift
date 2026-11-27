//
//  CDCalendarCard.swift
//  Grim
//
//  Created by rs on 27/11/2026.
//


//
//  CDCalendarCard.swift
//  Grim
//
//  Countdowns: the week calendar card at the top of the main screen.
//
//   • Greeting by time of day ("Good morning!") and "Week 2 of November"
//   • Round bell button: shows whether countdown alerts are on; tap to turn them on
//     (asks for permission, or opens Settings if they were turned off there)
//   • Scrollable row of day pills (weekday over day number), centred on today.
//     A small dot marks days that have a countdown. Tap a day to show only that day's
//     countdowns; tap it again (or "Today") to clear.
//
//  Uses CDStyle tokens only, so it follows the Accent Theme like the rest of Countdowns.
//

import SwiftUI
import UserNotifications

struct CDCalendarCard: View {
    /// Current time from the parent (refreshes every 30 s there).
    let now: Date
    let events: [CountdownEvent]
    /// nil = no day filter. Holds the start of the selected day.
    @Binding var selectedDay: Date?

    /// How many days to show before and after today.
    var daysBack = 7
    var daysAhead = 30

    @State private var alertsOn: Bool? = nil
    @Environment(\.scenePhase) private var scenePhase

    private let cal = Calendar.current

    private var today: Date { cal.startOfDay(for: now) }

    private var days: [Date] {
        (-daysBack...daysAhead).compactMap { cal.date(byAdding: .day, value: $0, to: today) }
    }

    /// Accent of the first countdown on each day (start-of-day → colour), for the dots.
    private var dotColors: [Date: Color] {
        var map: [Date: Color] = [:]
        for e in events.sorted(by: { $0.targetDate < $1.targetDate }) {
            let d = cal.startOfDay(for: e.targetDate)
            if map[d] == nil { map[d] = e.accentColor }
        }
        return map
    }

    private var greeting: String {
        switch cal.component(.hour, from: now) {
        case 5..<12:  return "Good morning!"
        case 12..<17: return "Good afternoon!"
        case 17..<22: return "Good evening!"
        default:      return "Good night!"
        }
    }

    /// "Week 2 of November", for the selected day (or today).
    private var weekLine: String {
        let d = selectedDay ?? today
        let week = cal.component(.weekOfMonth, from: d)
        return "Week \(week) of \(d.formatted(.dateTime.month(.wide)))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(greeting)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(CDStyle.textPrimary)
                    Text(weekLine)
                        .font(.system(size: 14))
                        .foregroundColor(CDStyle.textTertiary)
                        .contentTransition(.numericText())
                        .animation(.smooth(duration: 0.3), value: weekLine)
                }
                Spacer(minLength: 0)
                if selectedDay != nil {
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { selectedDay = nil }
                    } label: {
                        Text("Today")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(CDStyle.textPrimary)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(Capsule().fill(CDStyle.surfaceRaised))
                            .overlay(Capsule().strokeBorder(CDStyle.hairline, lineWidth: 1))
                    }
                    .buttonStyle(CDPressStyle())
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
                bellButton
            }
            .padding(.horizontal, 18)

            dayStrip
        }
        .padding(.vertical, 18)
        .cdCard()
        .onAppear(perform: refreshAlertStatus)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshAlertStatus() }   // back from Settings
        }
    }

    // MARK: Bell

    private var bellButton: some View {
        Button(action: bellTapped) {
            Image(systemName: alertsOn == false ? "bell.slash.fill" : "bell.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(alertsOn == false ? CDStyle.textTertiary : CDStyle.textPrimary)
                .frame(width: 46, height: 46)
                .background(Circle().fill(CDStyle.surfaceRaised))
                .overlay(Circle().strokeBorder(CDStyle.hairline, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(CDPressStyle(scale: 0.9))
        .accessibilityLabel(alertsOn == false ? "Countdown alerts are off" : "Countdown alerts are on")
    }

    private func bellTapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            DispatchQueue.main.async {
                switch settings.authorizationStatus {
                case .denied:
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                default:
                    NotificationManager.requestPermission { granted in
                        alertsOn = granted
                        if granted { NotificationManager.rescheduleAll(events) }
                    }
                }
            }
        }
    }

    private func refreshAlertStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let on: Bool
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral: on = true
            default: on = false
            }
            DispatchQueue.main.async { alertsOn = on }
        }
    }

    // MARK: Day strip

    private var dayStrip: some View {
        let dots = dotColors
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(days, id: \.self) { day in
                        dayPill(day, dot: dots[day])
                            .id(day)
                    }
                }
                .padding(.horizontal, 18)
            }
            .onAppear {
                proxy.scrollTo(selectedDay ?? today, anchor: .center)
            }
            .onChange(of: selectedDay) { _, newValue in
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                    proxy.scrollTo(newValue ?? today, anchor: .center)
                }
            }
        }
    }

    private func dayPill(_ day: Date, dot: Color?) -> some View {
        let isToday = day == today
        // With no day picked, today wears the highlight (like the reference design).
        let isOn = selectedDay.map { $0 == day } ?? isToday
        let isPastDay = day < today
        let accent = CDStyle.accent

        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                // Tapping the current choice again clears the filter.
                selectedDay = (selectedDay == day) ? nil : day
            }
        } label: {
            VStack(spacing: 0) {
                Text(day.formatted(.dateTime.weekday(.abbreviated)))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(isOn ? CDStyle.textPrimary : (isPastDay ? CDStyle.textTertiary : CDStyle.textSecondary))
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(isOn ? accent.opacity(0.28) : CDStyle.surfaceRaised)

                ZStack(alignment: .bottom) {
                    Text(day.formatted(.dateTime.day(.twoDigits)))
                        .font(.system(size: 17, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundColor(isOn ? .black : (isPastDay ? CDStyle.textTertiary : CDStyle.textPrimary))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if let dot {
                        Circle()
                            .fill(isOn ? Color.black.opacity(0.55) : dot)
                            .frame(width: 5, height: 5)
                            .padding(.bottom, 4)
                    }
                }
                .frame(height: 36)
                .background(isOn ? accent : CDStyle.surface)
            }
            .frame(width: 52)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isToday && !isOn ? accent.opacity(0.7) : CDStyle.hairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(CDPressStyle(scale: 0.92))
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).day().month(.wide))
                            + (isToday ? ", today" : "")
                            + (dot != nil ? ", has countdowns" : ""))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
