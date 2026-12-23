//
//  DiscoverDesigns.swift
//  Grim
//
//  Trial layouts for Discover (gear menu › Discover Design). "Current" is the normal screen and the default.
//  Same data, same title pages, same player: only the layout differs. To drop the trial, delete this file and the
//  `design` parts of DiscoverView.
//

import SwiftUI

enum DiscoverDesign: String, CaseIterable, Identifiable {
    case current, resume, wall, stage

    static let storageKey = "discover.design"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .current: return "Current"
        case .resume: return "Resume First"
        case .wall: return "Poster Wall"
        case .stage: return "Stage"
        }
    }

    var symbol: String {
        switch self {
        case .current: return "rectangle.split.1x2"
        case .resume: return "play.rectangle"
        case .wall: return "square.grid.3x3"
        case .stage: return "rectangle.portrait"
        }
    }
}

// MARK: - Shared text

enum DiscoverText {
    /// "مسلسل المنظمة" -> "المنظمة". The word is on nearly every title and pushes the name out of sight.
    static func name(_ raw: String) -> String {
        let prefix = "مسلسل "
        guard raw.hasPrefix(prefix) else { return raw }
        let rest = raw.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? raw : rest
    }

    /// "Qrmzi - Turkish Series" -> "Qrmzi", as long as that still tells the catalogs apart.
    @MainActor static func label(_ row: DiscoverModel.Row, among rows: [DiscoverModel.Row]) -> String {
        func short(_ t: String) -> String { t.components(separatedBy: " - ").first ?? t }
        let mine = short(row.ref.title)
        let same = rows.filter { short($0.ref.title) == mine }.count
        return same == 1 && !mine.isEmpty ? mine : row.ref.title
    }
}

extension CatalogItem {
    /// For display only; navigation keeps the original.
    var displayCopy: CatalogItem {
        CatalogItem(itemID: itemID, type: type, name: DiscoverText.name(name), poster: poster,
                    addonID: addonID, addonName: addonName, catalogName: catalogName)
    }
}

// MARK: - Starting playback from Discover

extension StreamingHub {
    /// Loads the title the way its page does and plays the episode the card stands for.
    func resume(_ entry: ContinueEntry) async throws {
        let loaded = try await client.detail(for: entry.catalogItem)
        try Task.checkCancellation()
        let detail = UpcomingEpisodes.apply(to: SeasonLayoutStore.shared.apply(to: loaded))
        let episode = detail.episodes.first { $0.id == entry.episodeID && $0.canTryPlay } ?? target(for: detail).episode
        play(episode, in: detail)
    }
}

@MainActor
@Observable
final class ContinueStarter {
    private(set) var loadingID: String?
    var failedName: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(_ entry: ContinueEntry, hub: StreamingHub) {
        guard loadingID != entry.id else { return }
        task?.cancel()
        loadingID = entry.id
        task = Task {
            do { try await hub.resume(entry) }
            catch { if !Task.isCancelled { failedName = DiscoverText.name(entry.name) } }
            if !Task.isCancelled { loadingID = nil }
        }
    }

    /// Leaving Discover: the player must not open over another screen.
    func cancel() {
        task?.cancel()
        loadingID = nil
    }
}

/// What a Continue Watching card says and how far along it is.
@MainActor
struct ContinueState {
    let ratio: Double
    let line: String
    let action: String

    init(_ entry: ContinueEntry, hub: StreamingHub) {
        _ = hub.progressVersion   // re-read after playback
        let p = entry.upNext ? nil : hub.engine.progress.entry(for: ProgressStore.key(entry.addonID, entry.episodeID))
        var fraction = 0.0
        var bits: [String] = []
        if entry.upNext { bits.append("Up next") }
        if !entry.single { bits.append("S\(entry.season) · E\(entry.number)") }
        if let p, p.duration > 0 {
            fraction = min(max(p.position / p.duration, 0), 1)
            if p.duration > p.position { bits.append("\(max(Int((p.duration - p.position) / 60), 1)) min left") }
        }
        ratio = fraction
        line = bits.joined(separator: " · ")
        action = fraction > 0 ? "Resume" : "Play"
    }
}

private struct ContinueMenu: ViewModifier {
    @Environment(StreamingHub.self) private var hub
    let entry: ContinueEntry

    func body(content: Content) -> some View {
        content.contextMenu {
            PosterMenuButtons(item: entry.catalogItem)
            Button(role: .destructive) { hub.history.remove(entry.id) } label: {
                Label("Remove from Continue Watching", systemImage: "xmark.circle")
            }
        }
    }
}

/// White play button that fills up with how far the episode is.
private struct ResumeButton: View {
    @Environment(StreamingHub.self) private var hub
    let entry: ContinueEntry
    let starter: ContinueStarter
    var height: CGFloat = 46

    var body: some View {
        let state = ContinueState(entry, hub: hub)
        let loading = starter.loadingID == entry.id
        Button { starter.start(entry, hub: hub) } label: {
            HStack(spacing: 8) {
                if loading { ProgressView().tint(.black).controlSize(.small) }
                else { Image(systemName: "play.fill").font(.system(size: 14, weight: .bold)) }
                Text(state.action).font(.system(size: 16, weight: .bold, design: .rounded))
            }
            .foregroundColor(.black)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background { fill(state.ratio) }
            .clipShape(Capsule())
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel("\(state.action) \(DiscoverText.name(entry.name)), \(state.line)")
    }

    private func fill(_ ratio: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Color.white
                AccentThemeManager.shared.current.soft.opacity(0.75).frame(width: geo.size.width * ratio)
            }
        }
    }
}

private struct Poster: View {
    let url: URL?
    let title: String
    var corner: CGFloat = 14

    var body: some View {
        PosterImage(url: url, title: title)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
    }
}

// MARK: - Catalog chips and grid (Resume First, Poster Wall)

struct CatalogChips: View {
    let rows: [DiscoverModel.Row]
    @Binding var selected: String?

    var body: some View {
        if rows.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    BigChip(title: "All", isOn: selected == nil) { selected = nil }
                    ForEach(rows) { row in
                        BigChip(title: DiscoverText.label(row, among: rows), isOn: selected == row.id) { selected = row.id }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

private struct BigChip: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundColor(isOn ? .black : .white)
                .lineLimit(1)
                .padding(.horizontal, 18)
                .frame(height: 44)
                .background(Capsule().fill(isOn ? Color.white : Color.white.opacity(0.12)))
        }
        .buttonStyle(CardPressStyle(scale: 0.94))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Three posters a row. `more` adds a See All button for the rest of one catalog.
struct PosterGrid: View {
    let items: [CatalogItem]
    var more: CatalogRef? = nil

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3)

    var body: some View {
        VStack(spacing: 18) {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(items) { item in
                    NavigationLink(value: item) { PosterCard(item: item.displayCopy) }
                        .buttonStyle(CardPressStyle())
                }
            }
            if let more {
                NavigationLink(value: more) {
                    Text("See All")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(CardPressStyle())
            }
        }
        .padding(.horizontal, 16)
    }

    /// One title from each catalog in turn. A show listed by two catalogs appears once (each catalog's own chip
    /// still lists all of its titles).
    static func merged(_ rows: [DiscoverModel.Row], perRow: Int = 30) -> [CatalogItem] {
        var seen = Set<String>()
        var out: [CatalogItem] = []
        let longest = min(rows.map(\.items.count).max() ?? 0, perRow)
        for i in 0..<longest {
            for row in rows where row.items.indices.contains(i) {
                let item = row.items[i]
                let name = DiscoverText.name(item.name).lowercased().filter { $0.isLetter || $0.isNumber }
                if seen.insert("\(item.type)|\(name.isEmpty ? item.itemID : name)").inserted { out.append(item) }
            }
        }
        return out
    }
}

// MARK: - 1. Resume First

/// Big Continue Watching cards: the whole poster, with the play button next to it.
struct ResumeHero: View {
    let entries: [ContinueEntry]
    let starter: ContinueStarter

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Continue Watching")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(entries) { entry in
                        ResumeCard(entry: entry, starter: starter)
                            .containerRelativeFrame(.horizontal) { width, _ in min(max(width - 32, 260), 420) }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .frame(height: 204)
        }
    }
}

private struct ResumeCard: View {
    @Environment(StreamingHub.self) private var hub
    let entry: ContinueEntry
    let starter: ContinueStarter

    var body: some View {
        let url = hub.posters.url(for: entry.id) ?? entry.cardImage
        HStack(alignment: .bottom, spacing: 16) {
            NavigationLink(value: entry.catalogItem) { Poster(url: url, title: entry.name) }
                .buttonStyle(CardPressStyle())
                .accessibilityLabel("Open \(DiscoverText.name(entry.name))")
            VStack(alignment: .leading, spacing: 4) {
                Text(DiscoverText.name(entry.name))
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(3)
                    .minimumScaleFactor(0.8)
                Text(ContinueState(entry, hub: hub).line)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white.opacity(0.8))
                    .lineLimit(2)
                ResumeButton(entry: entry, starter: starter).padding(.top, 10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(height: 204)
        .background { BlurredPoster(url: url, title: entry.name, radius: 30, dim: 0.55) }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 24, style: .continuous))
        .modifier(ContinueMenu(entry: entry))
    }
}

/// The poster's own colours as a background.
struct BlurredPoster: View {
    let url: URL?
    let title: String
    let radius: CGFloat
    let dim: Double

    var body: some View {
        ZStack {
            BS.cardFill
            if url != nil {
                Color.clear
                    .overlay { PosterImage(url: url, title: title).scaleEffect(1.3).blur(radius: radius) }
                    .clipped()
                Color.black.opacity(dim)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 2. Poster Wall

/// Continue Watching as a bar above the tab bar (like the mini music player); swipe for the other titles.
struct ContinueDock: View {
    let entries: [ContinueEntry]
    let starter: ContinueStarter
    static let height: CGFloat = 76

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 10) {
                ForEach(entries) { entry in
                    DockCard(entry: entry, starter: starter)
                        .containerRelativeFrame(.horizontal) { width, _ in
                            entries.count > 1 ? min(max(width - 28, 260), 440) : width
                        }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 12, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .frame(height: Self.height)
    }
}

private struct DockCard: View {
    @Environment(StreamingHub.self) private var hub
    let entry: ContinueEntry
    let starter: ContinueStarter

    var body: some View {
        let state = ContinueState(entry, hub: hub)
        HStack(spacing: 12) {
            NavigationLink(value: entry.catalogItem) {
                HStack(spacing: 12) {
                    Poster(url: hub.posters.url(for: entry.id) ?? entry.cardImage, title: entry.name, corner: 10)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(DiscoverText.name(entry.name))
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                        Text(state.line)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.white.opacity(0.7))
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(CardPressStyle())
            playButton(state)
        }
        .padding(8)
        .frame(height: ContinueDock.height)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(red: 0.13, green: 0.14, blue: 0.18)))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 22, style: .continuous))
        .modifier(ContinueMenu(entry: entry))
    }

    private func playButton(_ state: ContinueState) -> some View {
        Button { starter.start(entry, hub: hub) } label: {
            ZStack {
                Circle().stroke(Color.white.opacity(0.18), lineWidth: 3)
                Circle().trim(from: 0, to: state.ratio)
                    .stroke(BS.link, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Circle().fill(Color.white).padding(5)
                if starter.loadingID == entry.id { ProgressView().tint(.black).controlSize(.small) }
                else { Image(systemName: "play.fill").font(.system(size: 15, weight: .bold)).foregroundColor(.black).offset(x: 1) }
            }
            .frame(width: 48, height: 48)
            .contentShape(Circle())
        }
        .buttonStyle(CardPressStyle(scale: 0.92))
        .padding(.trailing, 4)
        .accessibilityLabel("\(state.action) \(DiscoverText.name(entry.name)), \(state.line)")
    }
}

// MARK: - 3. Stage

struct StageItem: Identifiable, Equatable {
    let item: CatalogItem
    var entry: ContinueEntry? = nil
    var id: String { item.id }
    var poster: URL? { entry?.cardImage ?? item.poster }
}

/// One title at a time: a big poster to swipe, what it is, and one button.
struct StageView: View {
    @Environment(StreamingHub.self) private var hub
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let entries: [ContinueEntry]
    let rows: [DiscoverModel.Row]
    let starter: ContinueStarter
    /// nil = Continue Watching (or the first catalog when there is nothing to continue).
    @Binding var deckID: String?
    @Binding var centered: String?
    let posterWidth: CGFloat

    static func deck(_ id: String?, entries: [ContinueEntry], rows: [DiscoverModel.Row]) -> [StageItem] {
        if let row = rows.first(where: { $0.id == id }) { return row.items.map { StageItem(item: $0) } }
        if !entries.isEmpty { return entries.map { StageItem(item: $0.catalogItem, entry: $0) } }
        return rows.first?.items.map { StageItem(item: $0) } ?? []
    }

    var body: some View {
        let deck = Self.deck(deckID, entries: entries, rows: rows)
        VStack(spacing: 18) {
            chips
            if deck.isEmpty {
                ProgressView().tint(.white).frame(height: posterWidth * 1.5)
            } else {
                posters(deck)
                if let current = deck.first(where: { $0.id == centered }) ?? deck.first { info(current) }
            }
        }
    }

    private var chips: some View {
        let live = rows.contains { $0.id == deckID } ? deckID : nil
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if !entries.isEmpty { BigChip(title: "Continue", isOn: live == nil) { select(nil) } }
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    BigChip(title: DiscoverText.label(row, among: rows),
                            isOn: live == row.id || (live == nil && entries.isEmpty && index == 0)) { select(row.id) }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func select(_ id: String?) {
        centered = nil
        deckID = id
    }

    private func posters(_ deck: [StageItem]) -> some View {
        let still = reduceMotion
        return GeometryReader { geo in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(deck) { item in
                        NavigationLink(value: item.item) {
                            Poster(url: hub.posters.url(for: item.id) ?? item.poster, title: item.item.name, corner: 24)
                                .frame(width: posterWidth, height: posterWidth * 1.5)
                        }
                        .buttonStyle(CardPressStyle())
                        .accessibilityLabel("Open \(DiscoverText.name(item.item.name))")
                        .scrollTransition(.interactive.threshold(.centered), axis: .horizontal) { view, phase in
                            view
                                .scaleEffect(still ? 1 : 1 - 0.14 * min(abs(phase.value), 1))
                                .opacity(1 - 0.45 * min(abs(phase.value), 1))
                        }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, max((geo.size.width - posterWidth) / 2, 0), for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $centered, anchor: .center)
            .scrollClipDisabled()
        }
        .frame(height: posterWidth * 1.5)
        .id(deckID ?? "continue")   // another deck starts at its first title
        .sensoryFeedback(.selection, trigger: centered) { old, new in old != nil && new != nil }
    }

    private func info(_ current: StageItem) -> some View {
        VStack(spacing: 4) {
            Text(DiscoverText.name(current.item.name))
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            Text(current.entry.map { ContinueState($0, hub: hub).line } ?? current.item.type.capitalized)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.white.opacity(0.8))
            HStack(spacing: 10) {
                if let entry = current.entry { ResumeButton(entry: entry, starter: starter, height: 52) }
                else { openButton(current.item) }
                heart(current.item)
            }
            .padding(.top, 12)
        }
        .padding(.horizontal, 24)
    }

    private func openButton(_ item: CatalogItem) -> some View {
        NavigationLink(value: item) {
            Text(item.type.lowercased() == "movie" ? "Open" : "Episodes")
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .foregroundColor(.black)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(Capsule().fill(Color.white))
        }
        .buttonStyle(CardPressStyle())
    }

    private func heart(_ item: CatalogItem) -> some View {
        let on = hub.favorites.contains(item.id)
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            hub.favorites.toggle(item)
        } label: {
            Image(systemName: on ? "heart.fill" : "heart")
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(on ? AccentThemeManager.shared.current.soft : .white)
                .frame(width: 52, height: 52)
                .background(Circle().fill(Color.black.opacity(0.45)))
        }
        .buttonStyle(CardPressStyle(scale: 0.92))
        .accessibilityLabel(on ? "Remove from My Library" : "Add to My Library")
    }
}
