//
//  GBTime.swift
//  Grim
//
//  Created by rs on 05/11/2026.
//


//
//  GameBrainComponents.swift
//  Grim
//
//  Shared building blocks of the GameBrain screens: colors, release styling, countdown pill,
//  remote art, heart button, news card and the game card (Games + Discover tabs).
//

import SwiftUI

let gbAccent   = Color(red: 0.62, green: 0.64, blue: 0.68)   // cool gray
let gbSoon     = Color.white.opacity(0.85)
let gbUpcoming = Color.white.opacity(0.85)
let gbReleased = Color.white.opacity(0.85)

enum GBTime {
    static let formatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()
    static func text(_ date: Date?) -> String {
        guard let date else { return "" }
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

struct GBGameRoute: Hashable { let id: Int }

/// Portrait cover for posters. Falls back to the thumbnail, but never to a screenshot
/// (older cached Discover data stored a screenshot as `imageURL`, which showed up as a backdrop).
func gbPoster(_ g: GameBrainGame) -> URL? {
    if let cover = g.coverURL { return cover }
    if let shot = g.screenshots?.first, g.imageURL == shot { return nil }
    return g.imageURL
}

/// Wide art for card backdrops.
func gbBackdrop(_ g: GameBrainGame) -> URL? {
    if let shot = g.screenshots?.first { return gbHiRes(shot) }
    return g.imageURL ?? g.coverURL
}

/// Hiding the system back button also switches off the edge-swipe-back gesture.
/// This puts it back for the screen it is attached to (and never at a stack's root),
/// then hands the gesture back to the system when the screen goes away.
struct GBSwipeBackEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private weak var previousDelegate: UIGestureRecognizerDelegate?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let pop = navigationController?.interactivePopGestureRecognizer else { return }
            if pop.delegate !== self { previousDelegate = pop.delegate }
            pop.delegate = self
            pop.isEnabled = true
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if let pop = navigationController?.interactivePopGestureRecognizer, pop.delegate === self {
                pop.delegate = previousDelegate
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            (navigationController?.viewControllers.count ?? 0) > 1
        }
    }
}

extension View {
    func gbSwipeBack() -> some View {
        background(GBSwipeBackEnabler().frame(width: 0, height: 0))
    }
}

/// Square dark toolbar button (same look as the detail screen).
struct GBNavIcon: View {
    let name: String
    var body: some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 40, height: 40)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.1)))
    }
}

/// IGDB screenshots default to 889×500; the backdrop is shown full-width, so ask for 1080p.
func gbHiRes(_ url: URL) -> URL {
    URL(string: url.absoluteString.replacingOccurrences(of: "t_screenshot_big", with: "t_1080p")) ?? url
}

// MARK: - Release styling

extension GameBrainGame {
    func tint(now: Date = Date()) -> Color {
        switch releaseStatus(now: now) {
        case .today:                    return gbSoon
        case .upcoming(let d):          return d <= 7 ? gbSoon : gbUpcoming
        case .expected:                 return gbUpcoming
        case .released, .releasedEarlier: return gbReleased
        case .unknown, .yearOnly:       return .gray
        }
    }

    func releaseIcon(now: Date = Date()) -> String {
        switch releaseStatus(now: now) {
        case .today:                      return "party.popper.fill"
        case .upcoming, .expected:        return "clock.fill"
        case .released, .releasedEarlier: return "checkmark.seal.fill"
        case .unknown, .yearOnly:         return "calendar"
        }
    }
}

/// Small capsule with the smart countdown. Re-evaluates hourly so it rolls over at midnight.
struct GBCountdownPill: View {
    let game: GameBrainGame

    var body: some View {
        TimelineView(.periodic(from: .now, by: 3600)) { context in
            let now = context.date
            let tint = game.tint(now: now)
            HStack(spacing: 5) {
                Image(systemName: game.releaseIcon(now: now))
                    .font(.system(size: 10, weight: .bold))
                Text(game.countdownText(now: now))
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .lineLimit(1)
            }
            .foregroundColor(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.black.opacity(0.55)))
            .background(Capsule().fill(tint.opacity(0.18)))
            .overlay(Capsule().stroke(tint.opacity(0.45), lineWidth: 1))
        }
    }
}

/// Remote image that fills its frame; shows a controller glyph while loading / when missing.
struct GBArt: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    Color.white.opacity(0.07)
                    Image(systemName: "gamecontroller.fill")
                        .font(.system(size: 26))
                        .foregroundColor(.white.opacity(0.2))
                }
            }
        }
    }
}

struct GBHeartButton: View {
    let game: GameBrainGame
    @ObservedObject private var store = GameBrainNewsStore.shared

    var body: some View {
        let on = store.isWishlisted(game)
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.snappy(duration: 0.2)) { store.toggleWishlist(game) }
        } label: {
            Image(systemName: on ? "heart.fill" : "heart")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(on ? gbAccent : .white.opacity(0.9))
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.black.opacity(0.5)))
                .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 1))
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(on ? "Remove from wishlist" : "Add to wishlist")
    }
}

/// Card fill: translucent glass (default) or an opaque dark fill (menu → "Solid cards") for busy wallpapers.
struct GBCellFill: View {
    let radius: CGFloat
    @AppStorage("gb_solid_cards") private var solid = false

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(solid ? Color(white: 0.11) : Color.white.opacity(0.045))
    }
}

// MARK: - News card (shared by the News tab and the detail screen)

struct GBNewsCard: View {
    let item: GameBrainNewsItem
    var showGameName = true
    let onOpen: (URL) -> Void

    @Environment(\.openURL) private var openURL

    private static let thumbWidth: CGFloat = 140
    private static let thumbHeight: CGFloat = 79

    var body: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            onOpen(item.url)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                thumbnail
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)
                    HStack(spacing: 6) {
                        FeedFaviconView(url: item.iconURL, size: 16, showsBackground: false)
                        Text(item.source)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(gbAccent)
                            .lineLimit(1)
                        let time = GBTime.text(item.published)
                        if !time.isEmpty {
                            Text("· \(time)")
                                .font(.system(size: 11))
                                .foregroundColor(.gray)
                                .lineLimit(1)
                        }
                    }
                    if showGameName {
                        Text(item.gameName)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white.opacity(0.7))
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(GBCellFill(radius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(LinearGradient(colors: [gbAccent.opacity(0.5), gbAccent.opacity(0)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { openURL(item.url) } label: { Label("Open in Safari", systemImage: "safari") }
            Button { UIPasteboard.general.string = item.url.absoluteString } label: {
                Label("Copy Link", systemImage: "doc.on.doc")
            }
            ShareLink(item: item.url) { Label("Share", systemImage: "square.and.arrow.up") }
        }
    }

    /// 16:9 thumbnail; images that aren't 16:9 are shown in full over a blurred copy of themselves.
    private var thumbnail: some View {
        AsyncImage(url: item.imageURL) { phase in
            switch phase {
            case .success(let image):
                ZStack {
                    image.resizable().scaledToFill()
                        .scaleEffect(1.3)
                        .blur(radius: 14)
                        .opacity(0.55)
                    image.resizable().scaledToFit()
                }
            default:
                ZStack {
                    Color.white.opacity(0.06)
                    FeedFaviconView(url: item.iconURL, size: 34)
                }
            }
        }
        .frame(width: Self.thumbWidth, height: Self.thumbHeight)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Game card (Games tab + Discover tab)

/// Wide backdrop fading into the card, portrait poster, title, developer · year, countdown pill, heart.
/// `newsCount` (followed games) or `hype` (Discover) fills the small stat in the corner.
struct GBGameCard: View {
    let game: GameBrainGame
    var newsCount: Int? = nil
    var hype: Int = 0

    var body: some View {
        let sub = [game.developer, game.year.map { String($0) }].compactMap { $0 }.joined(separator: " · ")
        let cardBG = Color(white: 0.09)

        ZStack(alignment: .topTrailing) {
            NavigationLink(value: GBGameRoute(id: game.id)) {
                VStack(alignment: .leading, spacing: 0) {
                    // Color.clear owns the size; the wide image is only an overlay.
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: 160)
                        .overlay { GBArt(url: gbBackdrop(game)) }
                        .clipped()
                        .overlay(LinearGradient(stops: [.init(color: .clear, location: 0.4),
                                                        .init(color: cardBG, location: 1)],
                                                startPoint: .top, endPoint: .bottom))

                    HStack(alignment: .bottom, spacing: 12) {
                        GBArt(url: gbPoster(game))
                            .frame(width: 64, height: 92)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color.white.opacity(0.12), lineWidth: 1))
                            .shadow(color: .black.opacity(0.5), radius: 8, y: 4)

                        VStack(alignment: .leading, spacing: 5) {
                            Text(game.name)
                                .font(.system(size: 18, weight: .bold))
                                .foregroundColor(.white)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            if !sub.isEmpty {
                                Text(sub)
                                    .font(.system(size: 12))
                                    .foregroundColor(.white.opacity(0.5))
                                    .lineLimit(1)
                            }
                            GBCountdownPill(game: game)
                        }
                        Spacer(minLength: 0)
                        VStack(alignment: .trailing, spacing: 8) {
                            if let newsCount {
                                Label("\(newsCount)", systemImage: "newspaper")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(.white.opacity(0.6))
                            } else if hype > 0 {
                                Label("\(hype)", systemImage: "flame.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(.white.opacity(0.6))
                            }
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.white.opacity(0.35))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                    .padding(.top, -46)   // poster overlaps the faded backdrop
                }
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(cardBG))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)

            GBHeartButton(game: game).padding(10)
        }
    }
}