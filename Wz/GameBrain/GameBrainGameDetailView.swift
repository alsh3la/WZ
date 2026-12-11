//
//  GameBrainGameDetailView.swift
//  Grim
//
//  Game detail screen (backdrop · poster · title · actions · about · screenshots · NEWS)
//  and the per-game custom backdrop store + picker.
//

import SwiftUI
import PhotosUI

// MARK: - Custom backdrops (per game: a screenshot or your own photo)

private enum GBBackdropChoice {
    case url(URL)
    case custom(UIImage)
}


@MainActor
private final class GBBackdropStore: ObservableObject {
    static let shared = GBBackdropStore()

    /// key → "url:<absolute url>" or "file:<file name>"
    @Published private(set) var raw: [String: String]
    private var images: [String: UIImage] = [:]
    private let defaultsKey = "gb_backdrops_v1"
    private let folder: URL

    private init() {
        raw = (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String]) ?? [:]
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        folder = base.appendingPathComponent("GameBrainBackdrops", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Same key for a Discover copy (negative id) and the followed copy of one game.
    private static func key(_ g: GameBrainGame) -> String {
        if let igdb = g.igdbID { return "igdb-\(igdb)" }
        return "gb-\(g.id)"
    }

    func hasChoice(for g: GameBrainGame) -> Bool { raw[Self.key(g)] != nil }

    func choice(for g: GameBrainGame) -> GBBackdropChoice? {
        let k = Self.key(g)
        guard let value = raw[k] else { return nil }
        if value.hasPrefix("url:") {
            return URL(string: String(value.dropFirst(4))).map { .url($0) }
        }
        if value.hasPrefix("file:") {
            if let img = images[k] { return .custom(img) }
            let path = folder.appendingPathComponent(String(value.dropFirst(5))).path
            if let img = UIImage(contentsOfFile: path) {
                images[k] = img
                return .custom(img)
            }
        }
        return nil
    }

    func setURL(_ url: URL, for g: GameBrainGame) {
        let k = Self.key(g)
        removeFile(k)
        images[k] = nil
        raw[k] = "url:" + url.absoluteString
        save()
    }

    /// Saves a photo from the library (downscaled, JPEG). Returns false if the data isn't an image.
    @discardableResult
    func setCustom(_ data: Data, for g: GameBrainGame) -> Bool {
        guard let original = UIImage(data: data) else { return false }
        let maxSide: CGFloat = 1600
        let scale = min(1, maxSide / max(original.size.width, original.size.height))
        let size = CGSize(width: original.size.width * scale, height: original.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            original.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let jpeg = image.jpegData(compressionQuality: 0.85) else { return false }

        let k = Self.key(g)
        let name = "\(k)-\(UUID().uuidString.prefix(6)).jpg"
        guard (try? jpeg.write(to: folder.appendingPathComponent(name))) != nil else { return false }
        removeFile(k)
        images[k] = image
        raw[k] = "file:" + name
        save()
        return true
    }

    func reset(for g: GameBrainGame) {
        let k = Self.key(g)
        removeFile(k)
        images[k] = nil
        raw[k] = nil
        save()
    }

    private func removeFile(_ k: String) {
        if let value = raw[k], value.hasPrefix("file:") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(String(value.dropFirst(5))))
        }
    }

    private func save() {
        UserDefaults.standard.set(raw, forKey: defaultsKey)
    }
}

/// "Change Backdrop": pick one of the game's screenshots, a photo from your library, or reset.
private struct GBBackdropPickerSheet: View {
    let game: GameBrainGame

    @ObservedObject private var backdrops = GBBackdropStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var pickedItem: PhotosPickerItem?
    @State private var failed = false

    private var options: [URL] {
        var seen = Set<URL>()
        return ((game.screenshots ?? []) + [game.imageURL].compactMap { $0 })
            .filter { seen.insert($0).inserted }
    }

    private var selectedURL: URL? {
        if case .url(let u)? = backdrops.choice(for: game) { return u }
        return nil
    }

    private var usingCustom: Bool {
        if case .custom? = backdrops.choice(for: game) { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Backdrop")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button("Done") { dismiss() }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)

            ScrollView {
                VStack(spacing: 14) {
                    PhotosPicker(selection: $pickedItem, matching: .images) {
                        row(icon: "photo.on.rectangle", title: "Choose from Photos",
                            checked: usingCustom)
                    }

                    if backdrops.hasChoice(for: game) {
                        Button { backdrops.reset(for: game) } label: {
                            row(icon: "arrow.counterclockwise", title: "Reset to Default", checked: false)
                        }
                        .buttonStyle(.plain)
                    }

                    if failed {
                        Text("Couldn't use that photo.")
                            .font(.system(size: 12)).foregroundColor(.red.opacity(0.85))
                    }

                    if !options.isEmpty {
                        Text("SCREENSHOTS")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .tracking(1.6)
                            .foregroundColor(.white.opacity(0.45))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)

                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                                  spacing: 10) {
                            ForEach(options, id: \.self) { url in
                                Button { backdrops.setURL(url, for: game) } label: { thumb(url) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
        }
        .background(Color(white: 0.08).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onChange(of: pickedItem) { _, item in
            guard let item else { return }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                if let data, backdrops.setCustom(data, for: game) {
                    failed = false
                    dismiss()
                } else {
                    failed = true
                }
                pickedItem = nil
            }
        }
    }

    private func row(icon: String, title: String, checked: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold))
            Text(title).font(.system(size: 15, weight: .semibold))
            Spacer(minLength: 0)
            if checked { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)) }
        }
        .foregroundColor(.white)
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.08)))
    }

    private func thumb(_ url: URL) -> some View {
        let on = selectedURL == url
        return Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay { GBArt(url: url) }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(on ? Color.white : Color.white.opacity(0.1), lineWidth: on ? 2 : 1))
            .overlay(alignment: .bottomTrailing) {
                if on {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundColor(.white)
                        .padding(6)
                }
            }
    }
}

// MARK: - Game detail (backdrop · poster · title · actions · about · screenshots · NEWS)

struct GameBrainGameDetailView: View {
    let gameID: Int
    let bottomInset: CGFloat

    @ObservedObject private var store = GameBrainNewsStore.shared

    /// Keeps the screen alive if the game is unfollowed AND unwishlisted while it is open.
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: GameBrainGame?
    @State private var safariItem: RSSSafariItem?
    @State private var descriptionExpanded = false
    @State private var loadingNews = false
    @State private var newsExhausted = false
    @State private var showBackdropPicker = false
    @ObservedObject private var backdrops = GBBackdropStore.shared

    private let pageBG = Color(white: 0.06)
    private let heroHeight: CGFloat = 360

    private var game: GameBrainGame? { store.game(id: gameID) ?? snapshot }

    var body: some View {
        ScrollView {
            if let game {
                VStack(alignment: .leading, spacing: 0) {
                    hero(game)
                    VStack(alignment: .leading, spacing: 24) {
                        header(game)
                        releaseRow(game)
                        trailerButton(game)
                        aboutSection(game)
                        screenshotsSection(game)
                        platformChips(game)
                        newsSection(game)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 20)
                    .padding(.bottom, bottomInset + 24)
                }
            } else {
                ProgressView().tint(.white).padding(.top, 160)
            }
        }
        .ignoresSafeArea(edges: .top)
        .background(pageBG.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .gbSwipeBack()
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { dismiss() } label: { navButton("arrow.left") }
                    .accessibilityLabel("Back")
            }
            if let game {
                ToolbarItem(placement: .topBarTrailing) { moreMenu(game) }
            }
        }
        .task {
            snapshot = store.game(id: gameID)
            guard let current = store.game(id: gameID) else { return }
            if store.needsDetails(current) {
                await store.refreshDetails(ids: [gameID])
            } else if current.igdbUpdated != nil, store.hasIGDB,
                      current.coverURL == nil || current.trailerChecked != true {
                // Saved before posters / trailers existed: fetch them once (IGDB, free).
                await store.refreshDetails(ids: [gameID], force: true)
            }
            let target = newsTarget(current)
            if store.isTracked(current), store.items(for: target.id).isEmpty {
                await store.refresh(only: [target.id])
            }
        }
        .onChange(of: store.game(id: gameID)) { _, new in
            if let new { snapshot = new }
        }
        .sheet(isPresented: $showBackdropPicker) {
            if let game { GBBackdropPickerSheet(game: game) }
        }
        .sheet(item: $safariItem) { item in RSSSafariView(url: item.url).ignoresSafeArea() }
    }

    // MARK: Hero (backdrop) + header (title · actions · poster)

    /// Wide screenshot, upgraded to 1080p, as the backdrop. Falls back to the thumbnail / cover.
    private func backdropURL(_ game: GameBrainGame) -> URL? {
        if let shot = game.screenshots?.first {
            let hi = shot.absoluteString.replacingOccurrences(of: "t_screenshot_big", with: "t_1080p")
            return URL(string: hi) ?? shot
        }
        return game.imageURL ?? game.coverURL
    }

    /// The user's pick (screenshot or own photo) if there is one, else the default backdrop.
    @ViewBuilder
    private func backdropImage(_ game: GameBrainGame) -> some View {
        switch backdrops.choice(for: game) {
        case .custom(let image)?:
            Image(uiImage: image).resizable().scaledToFill()
        case .url(let url)?:
            GBArt(url: gbHiRes(url))
        case nil:
            GBArt(url: backdropURL(game))
        }
    }

    private func posterURL(_ game: GameBrainGame) -> URL? {
        game.coverURL ?? game.imageURL
    }

    private func hero(_ game: GameBrainGame) -> some View {
        // Color.clear owns the layout size (screen width × heroHeight); the image is only an
        // overlay, so its wide natural size can never stretch the column past the screen.
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: heroHeight)
            .overlay { backdropImage(game) }
            .clipped()
            .overlay(
                LinearGradient(stops: [.init(color: .clear, location: 0.45),
                                       .init(color: pageBG.opacity(0.85), location: 0.85),
                                       .init(color: pageBG, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            )
            .overlay(alignment: .top) {
                // Keeps the back / menu buttons readable on bright art.
                LinearGradient(colors: [.black.opacity(0.4), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 120)
            }
    }

    private func header(_ game: GameBrainGame) -> some View {
        let sub = [game.developer, game.year.map { String($0) }]
            .compactMap { $0 }.joined(separator: " · ")
        let subtitle = sub.isEmpty ? (game.genre ?? "") : sub

        return HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text(game.name)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                }
                actionRow(game).padding(.top, 6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            GBArt(url: posterURL(game))
                .frame(width: 112, height: 160)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 1))
                .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
        }
        .padding(.top, -70)   // pulls the header up over the faded backdrop
    }

    private func actionRow(_ game: GameBrainGame) -> some View {
        let wished = store.isWishlisted(game)
        let following = store.isTracked(game)
        return HStack(spacing: 8) {
            Button { toggleFollow(game) } label: {
                Label(following ? "Following" : "Follow", systemImage: following ? "checkmark" : "plus")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(following ? .white : .black)
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(following ? Color.white.opacity(0.1) : Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(following ? 0.12 : 0), lineWidth: 1))
            }
            .buttonStyle(.plain)

            Button { toggleWishlist(game) } label: {
                Image(systemName: wished ? "heart.fill" : "heart")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.1)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(wished ? "Remove from wishlist" : "Add to wishlist")
        }
    }

    private func navButton(_ icon: String) -> some View {
        Image(systemName: icon)
            .font(.system(size: 16, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 40, height: 40)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.45)))
    }

    private func moreMenu(_ game: GameBrainGame) -> some View {
        Menu {
            Button { showBackdropPicker = true } label: {
                Label("Change Backdrop", systemImage: "photo")
            }
            if let link = game.link {
                ShareLink(item: link) { Label("Share", systemImage: "square.and.arrow.up") }
            }
            Button { toggleWishlist(game) } label: {
                Label(store.isWishlisted(game) ? "Remove from Wishlist" : "Add to Wishlist",
                      systemImage: store.isWishlisted(game) ? "heart.slash" : "heart")
            }
            Button { toggleFollow(game) } label: {
                Label(store.isTracked(game) ? "Unfollow" : "Follow",
                      systemImage: store.isTracked(game) ? "minus.circle" : "plus.circle")
            }
        } label: {
            navButton("ellipsis")
        }
        .accessibilityLabel("More")
    }

    // MARK: Release · about · screenshots · platforms

    /// One quiet line: countdown, exact date and rating. No colors, just white and gray.
    private func releaseRow(_ game: GameBrainGame) -> some View {
        TimelineView(.periodic(from: .now, by: 3600)) { context in
            let now = context.date
            HStack(spacing: 12) {
                Image(systemName: game.releaseIcon(now: now))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.7))
                    .frame(width: 38, height: 38)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.08)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(game.countdownText(now: now))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                    Text(game.dateText)
                        .font(.system(size: 13))
                        .foregroundColor(.white.opacity(0.5))
                }
                Spacer(minLength: 0)
                if let rating = game.rating {
                    Label("\(Int((rating * 100).rounded()))%", systemImage: "star.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white.opacity(0.7))
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))
        }
    }

    /// Opens the official trailer (YouTube) in the in-app Safari sheet. Hidden when IGDB has none.
    @ViewBuilder
    private func trailerButton(_ game: GameBrainGame) -> some View {
        if let url = game.trailerURL {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                safariItem = RSSSafariItem(url: url)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.black)
                        .frame(width: 38, height: 38)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Official Trailer")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                        Text("Watch on YouTube")
                            .font(.system(size: 13))
                            .foregroundColor(.white.opacity(0.5))
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white.opacity(0.35))
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Watch official trailer")
        }
    }

    @ViewBuilder
    private func aboutSection(_ game: GameBrainGame) -> some View {
        if let summary = game.summary {
            VStack(alignment: .leading, spacing: 8) {
                Text(summary)
                    .font(.system(size: 16))
                    .lineSpacing(4)
                    .foregroundColor(.white.opacity(0.65))
                    .lineLimit(descriptionExpanded ? nil : 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if summary.count > 200 {
                    Button(descriptionExpanded ? "Less" : "More") {
                        withAnimation(.snappy(duration: 0.2)) { descriptionExpanded.toggle() }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                }
            }
        } else if store.isLoadingDetails && game.detailsUpdated == nil {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(.white)
                Text("Loading details…").font(.system(size: 12)).foregroundColor(.gray)
            }
        }
    }

    @ViewBuilder
    private func screenshotsSection(_ game: GameBrainGame) -> some View {
        let shots = game.screenshots ?? []
        if !shots.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("SCREENSHOTS")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(shots, id: \.self) { url in
                            GBArt(url: url)
                                .frame(width: 240, height: 135)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
                .padding(.horizontal, -20)          // bleed to the screen edges
                .contentMargins(.horizontal, 20, for: .scrollContent)
            }
        }
    }

    @ViewBuilder
    private func platformChips(_ game: GameBrainGame) -> some View {
        if let platforms = game.platforms, !platforms.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("PLATFORMS")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(platforms, id: \.self) { name in
                            Text(name)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.white.opacity(0.75))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color.white.opacity(0.08)))
                        }
                    }
                }
            }
        }
    }

    // MARK: News section

    /// A Discover game (negative id) that has been followed keeps its news under the GameBrain game.
    private func newsTarget(_ game: GameBrainGame) -> GameBrainGame {
        guard game.id < 0, let igdb = game.igdbID else { return game }
        return store.trackedGames.first { $0.igdbID == igdb } ?? game
    }

    private func newsSection(_ game: GameBrainGame) -> some View {
        let target = newsTarget(game)
        let articles = store.items(for: target.id)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionTitle("NEWS")
                if !articles.isEmpty {
                    Text("\(articles.count)")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.45))
                }
                Spacer()
                if loadingNews || store.isRefreshing { ProgressView().controlSize(.small).tint(.white) }
                if store.isTracked(game), target.id > 0 {
                    Button {
                        store.pendingNewsGameID = target.id
                        dismiss()
                    } label: {
                        Label("News tab", systemImage: "arrow.up.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white.opacity(0.8))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }
            }

            if articles.isEmpty {
                VStack(spacing: 10) {
                    Text(target.id < 0 ? "Follow this game to see its news." : (newsExhausted ? "No news found for this game." : "No articles loaded yet."))
                        .font(.system(size: 13)).foregroundColor(.gray)
                    if !newsExhausted, target.id > 0 {
                        Button { loadMore(target) } label: {
                            Text(store.isTracked(game) ? "Load news" : "Load news (1 token)")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 16).padding(.vertical, 8)
                                .background(Capsule().fill(Color.white))
                        }
                        .buttonStyle(.plain)
                        .disabled(loadingNews)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            } else {
                ForEach(articles) { item in
                    GBNewsCard(item: item, showGameName: false) { safariItem = RSSSafariItem(url: $0) }
                }
                if newsExhausted {
                    Text("That's everything GameBrain has.")
                        .font(.system(size: 11)).foregroundColor(.gray)
                        .frame(maxWidth: .infinity)
                } else {
                    Button { loadMore(target) } label: {
                        Text(loadingNews ? "Loading…" : "Load more")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .disabled(loadingNews)
                }
            }

            if let error = store.lastError {
                Text(error.localizedDescription)
                    .font(.system(size: 11)).foregroundColor(.red.opacity(0.85))
                    .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: Helpers

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .tracking(1.6)
            .foregroundColor(.white.opacity(0.45))
    }

    private func toggleWishlist(_ game: GameBrainGame) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.snappy(duration: 0.2)) { store.toggleWishlist(game) }
    }

    private func toggleFollow(_ game: GameBrainGame) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if store.isTracked(game) {
            withAnimation(.snappy(duration: 0.2)) { store.untrack(game) }
        } else {
            let fromDiscover = game.id < 0
            Task {
                let id = await store.follow(game)
                if fromDiscover, let id {
                    store.pendingNewsGameID = id
                    dismiss()
                }
            }
        }
    }

    private func loadMore(_ game: GameBrainGame) {
        guard !loadingNews else { return }
        loadingNews = true
        Task {
            let added = await store.loadMore(for: game)
            if added == 0, store.lastError == nil { newsExhausted = true }
            loadingNews = false
        }
    }
}
