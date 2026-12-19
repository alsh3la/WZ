//
//  CountdownWidget.swift
//  GrimWidget (Widget Extension target)
//
//  Home Screen (small / medium / large) and Lock Screen widgets for the countdowns.
//  Reads the events the app saves into the shared App Group container.
//
//  Same look as the app's Countdowns screen (CountdownStyle.swift): flat near-black
//  surface, hairline borders, light rounded numerals in equal tiles, one muted accent
//  per event. No glows, no gradients on colour, no pink.
//
//  Requires iOS 17+.
//

import WidgetKit
import SwiftUI

// MARK: - Shared data (must match CountdownStore in the app)

private let appGroup   = AppGroup.id            // same App Group as CountdownStore.appGroup (resolved at runtime)
private let storageKey = "CountdownEvents"
/// Hex of the app's current Accent Theme, written by CountdownStore.save, so "theme" events match the app.
private let themeKey   = "CountdownThemeAccentHex"

/// Mirror of the app's CountdownEvent (same JSON), without the app-only dependencies.
struct WidgetEvent: Identifiable, Codable {
    var id: UUID
    var title: String
    var emoji: String
    var targetDate: Date
    var accentHex: String?
    var category: String?
    var createdAt: Date?
    /// Starts again this many days after reaching zero (same as the app). nil = one-off.
    var repeatDays: Int?

    var repeatLabel: String? {
        guard let n = repeatDays, n > 0 else { return nil }
        switch n {
        case 1: return "Every day"
        case 7: return "Every week"
        case 365: return "Every year"
        default: return "Every \(n) days"
        }
    }

    /// The next round after `now` for a repeating event that has ended (mirrors the app),
    /// so the widget keeps counting even before the app has been opened.
    func current(at now: Date) -> WidgetEvent {
        guard let n = repeatDays, n > 0, targetDate <= now else { return self }
        let cal = Calendar.current
        let elapsed = cal.dateComponents([.day], from: targetDate, to: now).day ?? 0
        var steps = elapsed / n + 1
        var next = cal.date(byAdding: .day, value: steps * n, to: targetDate) ?? targetDate
        while next <= now {
            steps += 1
            next = cal.date(byAdding: .day, value: steps * n, to: targetDate) ?? now.addingTimeInterval(86_400)
        }
        var e = self
        e.targetDate = next
        e.createdAt = cal.date(byAdding: .day, value: -n, to: next)
        return e
    }

    /// Used when neither the event nor the shared theme colour can be read: neutral slate.
    static let fallback = Color(red: 0.58, green: 0.64, blue: 0.72)

    var accent: Color {
        let raw = (accentHex == nil || accentHex == "theme" || accentHex?.uppercased() == "#7B6FFF")
            ? UserDefaults(suiteName: appGroup)?.string(forKey: themeKey)
            : accentHex
        return WidgetEvent.color(hex: raw) ?? Self.fallback
    }

    static func color(hex: String?) -> Color? {
        guard let hex else { return nil }
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard digits.count == 6, let v = UInt32(digits, radix: 16) else { return nil }
        return Color(red: Double((v >> 16) & 0xFF) / 255,
                     green: Double((v >> 8) & 0xFF) / 255,
                     blue: Double(v & 0xFF) / 255)
    }

    var categoryLabel: String? {
        guard let c = category?.trimmingCharacters(in: .whitespaces), !c.isEmpty else { return nil }
        return c
    }

    /// 0 → 1 share of the wait that has passed. Uses the creation date when known,
    /// otherwise a 30-day scale (empty at 30+ days out, full when due).
    func progress(at now: Date) -> Double {
        if let createdAt, targetDate > createdAt {
            return min(1, max(0, now.timeIntervalSince(createdAt) / targetDate.timeIntervalSince(createdAt)))
        }
        let days = Double(max(0, targetDate.timeIntervalSince(now))) / 86_400
        return 1 - min(days, 30) / 30
    }

    func remaining(at now: Date) -> (days: Int, hours: Int, minutes: Int) {
        let s = max(0, Int(targetDate.timeIntervalSince(now)))
        return (s / 86_400, (s % 86_400) / 3600, (s % 3600) / 60)
    }

    func isLastDay(at now: Date) -> Bool { targetDate.timeIntervalSince(now) < 86_400 }
}

private func loadUpcoming(after date: Date = Date()) -> [WidgetEvent] {
    let defaults = UserDefaults(suiteName: appGroup)
    guard let data = defaults?.data(forKey: storageKey),
          let all = try? JSONDecoder().decode([WidgetEvent].self, from: data) else { return [] }
    return all.map { $0.current(at: date) }
        .filter { $0.targetDate > date }
        .sorted { $0.targetDate < $1.targetDate }
}

// MARK: - Look (mirrors CDStyle in the app)

private enum WStyle {
    static let background    = Color(red: 0.035, green: 0.035, blue: 0.043)   // #09090B
    static let surfaceRaised = Color.white.opacity(0.07)
    static let hairline      = Color.white.opacity(0.08)
    static let textPrimary   = Color.white
    static let textSecondary = Color.white.opacity(0.62)
    static let textTertiary  = Color.white.opacity(0.36)

    static func numerals(_ size: CGFloat) -> Font {
        .system(size: size, weight: .light, design: .rounded).monospacedDigit()
    }
    static let eyebrow = Font.system(size: 9, weight: .semibold)
}

// MARK: - Timeline

struct CountdownEntry: TimelineEntry {
    let date: Date
    let events: [WidgetEvent]   // upcoming at `date`, soonest first
}

struct CountdownProvider: TimelineProvider {
    func placeholder(in context: Context) -> CountdownEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (CountdownEntry) -> Void) {
        let events = loadUpcoming()
        completion(events.isEmpty ? placeholder(in: context) : CountdownEntry(date: Date(), events: events))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CountdownEntry>) -> Void) {
        let now = Date()
        // Hourly entries for the next 12 hours keep the DAYS / HRS tiles exact; the final day
        // ticks by itself (Text .timer). Plus an entry the moment each of the next events passes.
        var dates = (0..<12).compactMap { Calendar.current.date(byAdding: .hour, value: $0, to: now) }
        dates += loadUpcoming(after: now).prefix(5).map(\.targetDate)
        let entries = Set(dates).sorted().map { CountdownEntry(date: $0, events: loadUpcoming(after: $0)) }
        let next = Calendar.current.date(byAdding: .hour, value: 12, to: now) ?? now.addingTimeInterval(43_200)
        completion(Timeline(entries: entries, policy: .after(next)))
    }
}

extension CountdownEntry {
    /// Placeholder + Xcode previews.
    static var sample: CountdownEntry {
        let now = Date()
        return CountdownEntry(date: now, events: [
            WidgetEvent(id: UUID(), title: "Summer Trip", emoji: "✈️",
                        targetDate: now.addingTimeInterval(86400 * 12 + 3600 * 5),
                        accentHex: "#2DD4BF", category: "Travel",
                        createdAt: now.addingTimeInterval(-86400 * 20), repeatDays: nil),
            WidgetEvent(id: UUID(), title: "Birthday", emoji: "🎂",
                        targetDate: now.addingTimeInterval(86400 * 40),
                        accentHex: "#FBBF24", category: "Family", createdAt: nil, repeatDays: 365),
            WidgetEvent(id: UUID(), title: "Project Deadline", emoji: "🚀",
                        targetDate: now.addingTimeInterval(86400 * 3),
                        accentHex: "#60A5FA", category: "Work", createdAt: nil, repeatDays: 14),
            WidgetEvent(id: UUID(), title: "Concert", emoji: "🎸",
                        targetDate: now.addingTimeInterval(86400 * 75),
                        accentHex: "#94A3B8", category: nil, createdAt: nil, repeatDays: nil),
        ].sorted { $0.targetDate < $1.targetDate })
    }
}

// MARK: - Building blocks

/// Event icon: emoji, ringed number ("num:30") or SF Symbol ("sf:gift"), on a soft accent tile.
private struct IconTile: View {
    let raw: String
    let accent: Color
    var side: CGFloat = 32

    var body: some View {
        content
            .frame(width: side, height: side)
            .background(RoundedRectangle(cornerRadius: side * 0.3, style: .continuous).fill(accent.opacity(0.14)))
    }

    @ViewBuilder private var content: some View {
        if raw.hasPrefix("num:"), let n = Int(raw.dropFirst(4)) {
            Text("\(n)")
                .font(.system(size: side * 0.32, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(accent)
                .frame(width: side * 0.66, height: side * 0.66)
                .overlay(Circle().strokeBorder(accent, lineWidth: 1.5))
        } else if raw.hasPrefix("sf:") {
            Image(systemName: String(raw.dropFirst(3)))
                .font(.system(size: side * 0.42, weight: .semibold))
                .foregroundStyle(accent)
        } else {
            Text(raw).font(.system(size: side * 0.48))
        }
    }
}

/// Plain-text icon for Lock Screen widgets (they can't draw the tile).
private func glyph(_ raw: String) -> String {
    if raw.hasPrefix("num:") { return String(raw.dropFirst(4)) }
    if raw.hasPrefix("sf:") { return "⏳" }
    return raw
}

private struct CategoryTag: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 8, weight: .bold))
            .tracking(0.6)
            .lineLimit(1)
            .foregroundStyle(WStyle.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .overlay(Capsule().strokeBorder(WStyle.hairline, lineWidth: 1))
    }
}

/// One number tile ("12" over "DAYS"), same as the app's hero tiles.
private struct DigitTile: View {
    let value: String
    let label: String
    var size: CGFloat = 26

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(WStyle.numerals(size))
                .foregroundStyle(WStyle.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText(countsDown: true))
            Text(label)
                .font(.system(size: 8, weight: .semibold))
                .tracking(1.1)
                .foregroundStyle(WStyle.textTertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(WStyle.surfaceRaised))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WStyle.hairline, lineWidth: 1))
    }
}

/// DAYS · HRS · MIN tiles, or one live h:mm:ss tile on the final day.
private struct DigitRow: View {
    let event: WidgetEvent
    let now: Date
    var size: CGFloat = 26
    var showsMinutes = true

    var body: some View {
        if event.isLastDay(at: now) {
            VStack(spacing: 2) {
                Text(event.targetDate, style: .timer)
                    .font(WStyle.numerals(size))
                    .foregroundStyle(WStyle.textPrimary)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text("TODAY")
                    .font(.system(size: 8, weight: .semibold))
                    .tracking(1.1)
                    .foregroundStyle(event.accent)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(WStyle.surfaceRaised))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WStyle.hairline, lineWidth: 1))
        } else {
            let r = event.remaining(at: now)
            HStack(spacing: 6) {
                DigitTile(value: "\(r.days)", label: "DAYS", size: size)
                DigitTile(value: String(format: "%02d", r.hours), label: "HRS", size: size)
                if showsMinutes {
                    DigitTile(value: String(format: "%02d", r.minutes), label: "MIN", size: size)
                }
            }
        }
    }
}

/// Thin progress line in the event's accent.
private struct ProgressLine: View {
    let event: WidgetEvent
    let now: Date

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(WStyle.hairline)
                Capsule().fill(event.accent)
                    .frame(width: max(3, geo.size.width * event.progress(at: now)))
            }
        }
        .frame(height: 3)
    }
}

/// Compact "12 d" / "3 mo" / live "04:12:33" pill for list rows.
private struct TimePill: View {
    let event: WidgetEvent
    let now: Date

    var body: some View {
        Group {
            if event.isLastDay(at: now) {
                Text(event.targetDate, style: .timer)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 64)
            } else {
                let d = event.remaining(at: now).days
                Text(d < 60 ? "\(d) d" : d < 730 ? "\(d / 30) mo" : "\(d / 365) yr")
            }
        }
        .font(.system(size: 11, weight: .semibold, design: .rounded))
        .monospacedDigit()
        .foregroundStyle(WStyle.textPrimary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(event.accent.opacity(0.16), in: Capsule())
    }
}

/// List row: date column · icon · title / time · pill (same as the app's timeline rows).
private struct EventRow: View {
    let event: WidgetEvent
    let now: Date
    var showsDateColumn = false
    var tile: CGFloat = 26

    var body: some View {
        HStack(spacing: 10) {
            if showsDateColumn {
                VStack(spacing: 0) {
                    Text(event.targetDate, format: .dateTime.day())
                        .font(WStyle.numerals(18))
                        .foregroundStyle(WStyle.textPrimary)
                    Text(event.targetDate.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                        .font(.system(size: 8, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(WStyle.textTertiary)
                }
                .frame(width: 30)
            }
            IconTile(raw: event.emoji, accent: event.accent, side: tile)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WStyle.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(showsDateColumn
                         ? event.targetDate.formatted(.dateTime.hour().minute())
                         : event.targetDate.formatted(.dateTime.day().month(.abbreviated)))
                    if event.repeatDays ?? 0 > 0 {
                        Image(systemName: "repeat").font(.system(size: 8, weight: .semibold))
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(WStyle.textTertiary)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            TimePill(event: event, now: now)
        }
    }
}

private struct Eyebrow: View {
    let text: String
    var color: Color = WStyle.textTertiary

    var body: some View {
        Text(text)
            .font(WStyle.eyebrow)
            .tracking(1.3)
            .foregroundStyle(color)
    }
}

private struct EmptyState: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "hourglass")
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(WStyle.textSecondary)
                .frame(width: 44, height: 44)
                .overlay(Circle().strokeBorder(WStyle.hairline, lineWidth: 1))
            Text("Nothing to count down to")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(WStyle.textPrimary)
            Text("Add one in the app")
                .font(.system(size: 10))
                .foregroundStyle(WStyle.textTertiary)
        }
        .multilineTextAlignment(.center)
    }
}

// MARK: - Widget view

struct CountdownWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: CountdownEntry

    var body: some View {
        if let first = entry.events.first {
            switch family {
            case .systemSmall:          small(first)
            case .systemMedium:         medium(first)
            case .systemLarge:          large(first)
            case .accessoryCircular:    circular(first)
            case .accessoryRectangular: rectangular(first)
            case .accessoryInline:      inline(first)
            default:                    small(first)
            }
        } else if family == .accessoryCircular || family == .accessoryRectangular || family == .accessoryInline {
            Text("No countdowns")
        } else {
            EmptyState()
        }
    }

    // MARK: Home Screen

    /// Icon + NEXT UP + title, shared by every size.
    private func titleBlock(_ e: WidgetEvent, tile: CGFloat, titleSize: CGFloat) -> some View {
        HStack(spacing: 10) {
            IconTile(raw: e.emoji, accent: e.accent, side: tile)
            VStack(alignment: .leading, spacing: 2) {
                Eyebrow(text: "NEXT UP", color: e.accent)
                Text(e.title)
                    .font(.system(size: titleSize, weight: .semibold))
                    .foregroundStyle(WStyle.textPrimary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private func small(_ e: WidgetEvent) -> some View {
        let r = e.remaining(at: entry.date)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                IconTile(raw: e.emoji, accent: e.accent, side: 32)
                Spacer(minLength: 4)
                if let c = e.categoryLabel { CategoryTag(text: c) }
            }
            Spacer(minLength: 6)
            Text(e.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(WStyle.textPrimary)
                .lineLimit(1)
            if e.isLastDay(at: entry.date) {
                Text(e.targetDate, style: .timer)
                    .font(WStyle.numerals(28))
                    .foregroundStyle(WStyle.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("\(r.days)")
                        .font(WStyle.numerals(40))
                        .foregroundStyle(WStyle.textPrimary)
                        .contentTransition(.numericText(countsDown: true))
                    Text(r.days == 1 ? "DAY" : "DAYS")
                        .font(.system(size: 9, weight: .semibold))
                        .tracking(1.1)
                        .foregroundStyle(WStyle.textTertiary)
                    Spacer(minLength: 0)
                    Text("\(r.hours)h")
                        .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(WStyle.textSecondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
            ProgressLine(event: e, now: entry.date)
                .padding(.top, 6)
            Text(e.targetDate, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
                .font(.system(size: 10))
                .foregroundStyle(WStyle.textTertiary)
                .padding(.top, 5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func medium(_ e: WidgetEvent) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                titleBlock(e, tile: 30, titleSize: 13)
                Spacer(minLength: 0)
                DigitRow(event: e, now: entry.date, size: 22, showsMinutes: false)
                ProgressLine(event: e, now: entry.date)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

            Rectangle().fill(WStyle.hairline).frame(width: 1)

            VStack(alignment: .leading, spacing: 9) {
                Eyebrow(text: "AFTER THAT")
                let others = Array(entry.events.dropFirst().prefix(3))
                if others.isEmpty {
                    Text("Add more countdowns in the app")
                        .font(.system(size: 11))
                        .foregroundStyle(WStyle.textTertiary)
                } else {
                    ForEach(others) { EventRow(event: $0, now: entry.date, tile: 24) }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func large(_ e: WidgetEvent) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                titleBlock(e, tile: 40, titleSize: 17)
                if let c = e.categoryLabel { CategoryTag(text: c) }
            }

            DigitRow(event: e, now: entry.date, size: 30)

            VStack(alignment: .leading, spacing: 6) {
                ProgressLine(event: e, now: entry.date)
                HStack {
                    Label(e.targetDate.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()),
                          systemImage: "calendar")
                    Spacer()
                    if let rep = e.repeatLabel {
                        Label(rep, systemImage: "repeat")
                    }
                    Text("\(Int(e.progress(at: entry.date) * 100))%")
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(WStyle.textTertiary)
            }

            Rectangle().fill(WStyle.hairline).frame(height: 1)

            Eyebrow(text: "AFTER THAT")
            let others = Array(entry.events.dropFirst().prefix(4))
            if others.isEmpty {
                Text("Add more countdowns in the app")
                    .font(.system(size: 12))
                    .foregroundStyle(WStyle.textTertiary)
            } else {
                VStack(spacing: 10) {
                    ForEach(others) { EventRow(event: $0, now: entry.date, showsDateColumn: true, tile: 28) }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Lock Screen

    private func circular(_ e: WidgetEvent) -> some View {
        let days = e.remaining(at: entry.date).days
        return Gauge(value: e.progress(at: entry.date)) {
            Text(glyph(e.emoji))
        } currentValueLabel: {
            if !e.isLastDay(at: entry.date) {
                Text("\(days)")
                    .font(.system(size: 18, weight: .light, design: .rounded))
                    .monospacedDigit()
            } else {
                Text(e.targetDate, style: .timer)
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .minimumScaleFactor(0.5)
            }
        }
        .gaugeStyle(.accessoryCircular)
    }

    private func rectangular(_ e: WidgetEvent) -> some View {
        let days = e.remaining(at: entry.date).days
        return VStack(alignment: .leading, spacing: 2) {
            Text("\(glyph(e.emoji)) \(e.title)")
                .font(.headline)
                .lineLimit(1)
                .widgetAccentable()
            if !e.isLastDay(at: entry.date) {
                Text("\(days) \(days == 1 ? "day" : "days") left")
                    .font(.system(size: 14, weight: .medium, design: .rounded))
            } else {
                Text(e.targetDate, style: .timer)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .monospacedDigit()
            }
            Gauge(value: e.progress(at: entry.date)) { EmptyView() }
                .gaugeStyle(.accessoryLinearCapacity)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ e: WidgetEvent) -> some View {
        let days = e.remaining(at: entry.date).days
        return Text("\(glyph(e.emoji)) \(e.title) · \(e.isLastDay(at: entry.date) ? "today" : "\(days)d")")
    }
}

// MARK: - Widget

struct CountdownWidget: Widget {
    let kind = "CountdownWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CountdownProvider()) { entry in
            CountdownWidgetView(entry: entry)
                .containerBackground(for: .widget) { WStyle.background }
                .environment(\.colorScheme, .dark)
        }
        .configurationDisplayName("Countdown")
        .description("Your next countdown with what's coming up after it.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge,
                            .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

@main
struct GrimWidgetBundle: WidgetBundle {
    var body: some Widget {
        CountdownWidget()
        GrimTransferLiveActivity()   // Drop transfers + downloads (GrimTransferLiveActivity.swift)
        GrimWakePCControl()          // Control Center (GrimControls.swift)
        GrimSendClipboardControl()
        GrimPCPowerControl()
    }
}

// MARK: - Previews

#Preview("Small", as: .systemSmall) { CountdownWidget() } timeline: { CountdownEntry.sample }
#Preview("Medium", as: .systemMedium) { CountdownWidget() } timeline: { CountdownEntry.sample }
#Preview("Large", as: .systemLarge) { CountdownWidget() } timeline: { CountdownEntry.sample }
#Preview("Lock · Rectangular", as: .accessoryRectangular) { CountdownWidget() } timeline: { CountdownEntry.sample }
#Preview("Lock · Circular", as: .accessoryCircular) { CountdownWidget() } timeline: { CountdownEntry.sample }
