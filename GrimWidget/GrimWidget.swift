//
//  CountdownWidget.swift
//  GrimWidget (Widget Extension target)
//
//  Home Screen (small / medium / large) and Lock Screen widgets for the countdowns.
//  Reads the events the app saves into the shared App Group container.
//
//  UI upgrade: accent-tinted glass background, emoji tiles, category chips,
//  a "how close" progress bar, an Up Next list, a new Large size and gauge-based
//  Lock Screen widgets. The data layer is unchanged (same JSON as CountdownEvent).
//
//  Requires iOS 17+.
//

import WidgetKit
import SwiftUI

// MARK: - Shared data (must match CountdownView in the app)

private let appGroup  = "group.RS.Grim"   // same App Group as CountdownView.appGroup
private let storageKey = "CountdownEvents"

/// Mirror of the app's CountdownEvent (same JSON), without the app-only dependencies.
struct WidgetEvent: Identifiable, Codable {
    var id: UUID
    var title: String
    var emoji: String
    var targetDate: Date
    var accentHex: String?
    var category: String?

    /// "theme" (follows the app's Accent Theme) can't be read here, so it falls back to this color.
    static let fallback = Color(red: 0.48, green: 0.44, blue: 1.0)

    var accent: Color {
        guard let hex = accentHex else { return Self.fallback }
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard digits.count == 6, let v = UInt32(digits, radix: 16) else { return Self.fallback }
        return Color(red: Double((v >> 16) & 0xFF) / 255,
                     green: Double((v >> 8) & 0xFF) / 255,
                     blue: Double(v & 0xFF) / 255)
    }

    var categoryLabel: String? {
        guard let c = category?.trimmingCharacters(in: .whitespaces), !c.isEmpty else { return nil }
        return c
    }
}

private func loadUpcoming(after date: Date = Date()) -> [WidgetEvent] {
    let defaults = UserDefaults(suiteName: appGroup)
    guard let data = defaults?.data(forKey: storageKey),
          let all = try? JSONDecoder().decode([WidgetEvent].self, from: data) else { return [] }
    return all.filter { $0.targetDate > date }.sorted { $0.targetDate < $1.targetDate }
}

private func daysLeft(from: Date, to: Date) -> Int {
    max(0, Calendar.current.dateComponents([.day], from: from, to: to).day ?? 0)
}

/// 0 → 1 as the event gets closer: empty at 30+ days out, full when it is due.
private func proximity(days: Int) -> Double {
    1 - Double(min(max(days, 0), 30)) / 30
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
        let events = loadUpcoming(after: now)
        // One entry now, plus one the moment each of the next events passes, so the widget moves on by itself.
        var entries = [CountdownEntry(date: now, events: events)]
        for e in events.prefix(5) {
            entries.append(CountdownEntry(date: e.targetDate, events: loadUpcoming(after: e.targetDate)))
        }
        // The ticking time is drawn by the system (Text .timer); this refresh keeps the day count right.
        let next = Calendar.current.nextDate(after: now, matching: DateComponents(hour: 0, minute: 1),
                                             matchingPolicy: .nextTime) ?? now.addingTimeInterval(3600)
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
                        accentHex: "#3DDBB5", category: "Travel"),
            WidgetEvent(id: UUID(), title: "Birthday", emoji: "🎂",
                        targetDate: now.addingTimeInterval(86400 * 40),
                        accentHex: "#FF6F91", category: "Family"),
            WidgetEvent(id: UUID(), title: "Project Deadline", emoji: "🚀",
                        targetDate: now.addingTimeInterval(86400 * 3),
                        accentHex: "#FFB65C", category: "Work"),
            WidgetEvent(id: UUID(), title: "Concert", emoji: "🎸",
                        targetDate: now.addingTimeInterval(86400 * 75),
                        accentHex: nil, category: nil),
        ].sorted { $0.targetDate < $1.targetDate })
    }
}

// MARK: - Building blocks

/// Dark base with a soft glow in the event's accent color.
private struct WidgetBackground: View {
    let accent: Color

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.05, green: 0.05, blue: 0.08),
                                    Color(red: 0.09, green: 0.08, blue: 0.14)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [accent.opacity(0.38), .clear],
                           center: .topTrailing, startRadius: 0, endRadius: 230)
            RadialGradient(colors: [accent.opacity(0.14), .clear],
                           center: .bottomLeading, startRadius: 0, endRadius: 180)
        }
    }
}

private struct EmojiTile: View {
    let emoji: String
    let accent: Color
    var side: CGFloat = 34

    var body: some View {
        RoundedRectangle(cornerRadius: side * 0.30, style: .continuous)
            .fill(LinearGradient(colors: [accent.opacity(0.34), accent.opacity(0.12)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: side, height: side)
            .overlay(
                RoundedRectangle(cornerRadius: side * 0.30, style: .continuous)
                    .stroke(accent.opacity(0.35), lineWidth: 1)
            )
            .overlay(Text(emoji).font(.system(size: side * 0.52)))
    }
}

private struct CategoryChip: View {
    let text: String
    let accent: Color

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 8, weight: .bold, design: .rounded))
            .tracking(0.8)
            .lineLimit(1)
            .foregroundStyle(accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(accent.opacity(0.16), in: Capsule())
    }
}

/// Thin capsule that fills as the event gets closer (30-day scale).
private struct ProximityBar: View {
    let event: WidgetEvent
    let now: Date
    var height: CGFloat = 5

    var body: some View {
        let value = proximity(days: daysLeft(from: now, to: event.targetDate))
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.10))
                Capsule()
                    .fill(LinearGradient(colors: [event.accent.opacity(0.65), event.accent],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(height, geo.size.width * value))
            }
        }
        .frame(height: height)
    }
}

/// Big "12 days", or a live h:mm:ss timer when under a day.
private struct TimeLeft: View {
    let event: WidgetEvent
    let now: Date
    var size: CGFloat = 34

    var body: some View {
        let days = daysLeft(from: now, to: event.targetDate)
        if days >= 1 {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(days)")
                    .font(.system(size: size, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text(days == 1 ? "day" : "days")
                    .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
            }
            .foregroundStyle(event.accent)
            .minimumScaleFactor(0.7)
            .lineLimit(1)
        } else {
            Text(event.targetDate, style: .timer)
                .font(.system(size: size * 0.8, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .foregroundStyle(event.accent)
        }
    }
}

/// Compact "12d" / "Today" capsule for list rows.
private struct DaysPill: View {
    let event: WidgetEvent
    let now: Date

    var body: some View {
        let d = daysLeft(from: now, to: event.targetDate)
        Text(d >= 1 ? "\(d)d" : "Today")
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(event.accent)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(event.accent.opacity(0.16), in: Capsule())
    }
}

private struct EventRow: View {
    let event: WidgetEvent
    let now: Date
    var tile: CGFloat = 28
    var showsDate = false

    var body: some View {
        HStack(spacing: 9) {
            EmojiTile(emoji: event.emoji, accent: event.accent, side: tile)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if showsDate {
                    Text(event.targetDate, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
            Spacer(minLength: 4)
            DaysPill(event: event, now: now)
        }
    }
}

private struct SectionLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .bold, design: .rounded))
            .tracking(1.2)
            .foregroundStyle(.white.opacity(0.4))
    }
}

private struct EmptyState: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "hourglass")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(WidgetEvent.fallback)
            Text("No upcoming countdowns")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.7))
            Text("Add one in the app")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.4))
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

    /// Hero card: used on its own (small) and as the left half of medium.
    private func hero(_ e: WidgetEvent, tile: CGFloat = 34, number: CGFloat = 34) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                EmojiTile(emoji: e.emoji, accent: e.accent, side: tile)
                Spacer(minLength: 4)
                if let c = e.categoryLabel { CategoryChip(text: c, accent: e.accent) }
            }
            Spacer(minLength: 4)
            Text(e.title)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
            TimeLeft(event: e, now: entry.date, size: number)
            ProximityBar(event: e, now: entry.date)
                .padding(.top, 5)
            Text(e.targetDate, format: .dateTime.day().month(.abbreviated).hour().minute())
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.5))
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func small(_ e: WidgetEvent) -> some View {
        hero(e)
    }

    private func medium(_ e: WidgetEvent) -> some View {
        HStack(alignment: .top, spacing: 14) {
            hero(e)
                .frame(maxWidth: 150)

            RoundedRectangle(cornerRadius: 1)
                .fill(Color.white.opacity(0.08))
                .frame(width: 1)

            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(text: "UP NEXT")
                let others = Array(entry.events.dropFirst().prefix(3))
                if others.isEmpty {
                    Text("Add more countdowns in the app")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                } else {
                    ForEach(others) { other in
                        EventRow(event: other, now: entry.date)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func large(_ e: WidgetEvent) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    EmojiTile(emoji: e.emoji, accent: e.accent, side: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(e.title)
                            .font(.system(size: 18, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            if let c = e.categoryLabel { CategoryChip(text: c, accent: e.accent) }
                            Text(e.targetDate, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    TimeLeft(event: e, now: entry.date, size: 44)
                }
                ProximityBar(event: e, now: entry.date, height: 6)
            }

            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)

            SectionLabel(text: "UP NEXT")
            let others = Array(entry.events.dropFirst().prefix(4))
            if others.isEmpty {
                Text("Add more countdowns in the app")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.45))
            } else {
                VStack(spacing: 11) {
                    ForEach(others) { other in
                        EventRow(event: other, now: entry.date, tile: 34, showsDate: true)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Lock Screen

    private func circular(_ e: WidgetEvent) -> some View {
        let days = daysLeft(from: entry.date, to: e.targetDate)
        return Gauge(value: proximity(days: days)) {
            Text(e.emoji)
        } currentValueLabel: {
            if days >= 1 {
                Text("\(days)")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .monospacedDigit()
            } else {
                Text(e.targetDate, style: .timer)
                    .font(.system(size: 10, weight: .bold))
                    .monospacedDigit()
                    .minimumScaleFactor(0.5)
            }
        }
        .gaugeStyle(.accessoryCircular)
    }

    private func rectangular(_ e: WidgetEvent) -> some View {
        let days = daysLeft(from: entry.date, to: e.targetDate)
        return VStack(alignment: .leading, spacing: 2) {
            Text("\(e.emoji) \(e.title)")
                .font(.headline)
                .lineLimit(1)
                .widgetAccentable()
            if days >= 1 {
                Text("\(days) \(days == 1 ? "day" : "days") left")
                    .font(.system(size: 14, weight: .semibold))
            } else {
                Text(e.targetDate, style: .timer)
                    .font(.system(size: 14, weight: .semibold))
                    .monospacedDigit()
            }
            Gauge(value: proximity(days: days)) { EmptyView() }
                .gaugeStyle(.accessoryLinearCapacity)
            Text(e.targetDate, format: .dateTime.day().month(.abbreviated).hour().minute())
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ e: WidgetEvent) -> some View {
        let days = daysLeft(from: entry.date, to: e.targetDate)
        return Text("\(e.emoji) \(e.title) · \(days >= 1 ? "\(days)d" : "today")")
    }
}

// MARK: - Widget

struct CountdownWidget: Widget {
    let kind = "CountdownWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CountdownProvider()) { entry in
            CountdownWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    WidgetBackground(accent: entry.events.first?.accent ?? WidgetEvent.fallback)
                }
                .environment(\.colorScheme, .dark)
        }
        .configurationDisplayName("Countdown")
        .description("Your next countdown, ticking live, with what's coming up after it.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge,
                            .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

@main
struct GrimWidgetBundle: WidgetBundle {
    var body: some Widget { CountdownWidget() }
}

// MARK: - Previews

#Preview("Small", as: .systemSmall) { CountdownWidget() } timeline: { CountdownEntry.sample }
#Preview("Medium", as: .systemMedium) { CountdownWidget() } timeline: { CountdownEntry.sample }
#Preview("Large", as: .systemLarge) { CountdownWidget() } timeline: { CountdownEntry.sample }
#Preview("Lock · Rectangular", as: .accessoryRectangular) { CountdownWidget() } timeline: { CountdownEntry.sample }
#Preview("Lock · Circular", as: .accessoryCircular) { CountdownWidget() } timeline: { CountdownEntry.sample }
