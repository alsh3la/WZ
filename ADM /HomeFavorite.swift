//
//  HomeFavorite.swift
//  Grim
//
//  Created by rs on 12/11/2026.
//


//
//  HomeFavorites.swift
//  Grim
//
//  Favorite websites on the browser's Home Screen (BrowserHomeView):
//   • HomeFavorite       – title + URL (Codable)
//   • HomeFavoritesStore – persistence (UserDefaults) + favicon cache (Application Support)
//   • HomeFavoritesSection – the icon grid shown on the Home Screen
//   • HomeFavoriteEditor   – add / edit sheet
//
//  Favicons are fetched once per site (apple-touch-icon → Google's favicon
//  service → /favicon.ico) with an ephemeral session, then kept on disk.
//
//  Requires iOS 17+.
//

import SwiftUI
import UIKit

// MARK: - Model

struct HomeFavorite: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var url: URL
    var dateAdded = Date()
}

// MARK: - Store

@MainActor
final class HomeFavoritesStore: ObservableObject {
    static let shared = HomeFavoritesStore()
    static let limit = 24

    private static let defaultsKey = "home.favorites"

    @Published private(set) var items: [HomeFavorite]
    /// Favicons by favorite id. Small, so they are all kept in memory.
    @Published private(set) var icons: [UUID: UIImage] = [:]

    private let iconFolder: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("HomeFavorites", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        iconFolder = dir

        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([HomeFavorite].self, from: data) {
            items = decoded
        } else {
            items = []
        }
        for item in items {
            if let image = UIImage(contentsOfFile: iconURL(item.id).path) { icons[item.id] = image }
        }
    }

    // MARK: Queries

    var isFull: Bool { items.count >= Self.limit }

    func contains(_ url: URL) -> Bool {
        let key = Self.siteKey(url)
        return items.contains { Self.siteKey($0.url) == key }
    }

    // MARK: Edits

    /// Adds a favorite. `icon` (e.g. the tab's current favicon) is shown right away;
    /// a better one is fetched in the background. Returns nil for duplicates or when full.
    @discardableResult
    func add(title: String, url: URL, icon: UIImage? = nil) -> HomeFavorite? {
        guard !contains(url), !isFull else { return nil }
        let favorite = HomeFavorite(title: Self.cleanTitle(title, url: url), url: url)
        items.append(favorite)
        persist()
        if let icon { setIcon(icon, for: favorite.id) }
        fetchIcon(for: favorite)
        return favorite
    }

    func update(id: UUID, title: String, url: URL) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let siteChanged = Self.siteKey(items[index].url) != Self.siteKey(url)
        items[index].title = Self.cleanTitle(title, url: url)
        items[index].url = url
        persist()
        if siteChanged {
            removeIcon(for: id)
            fetchIcon(for: items[index])
        }
    }

    func remove(id: UUID) {
        items.removeAll { $0.id == id }
        removeIcon(for: id)
        persist()
    }

    /// Fetches the site's icon again (long-press → Refresh Icon).
    func refreshIcon(id: UUID) {
        guard let favorite = items.first(where: { $0.id == id }) else { return }
        fetchIcon(for: favorite)
    }

    // MARK: Persistence

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    private func iconURL(_ id: UUID) -> URL {
        iconFolder.appendingPathComponent(id.uuidString).appendingPathExtension("png")
    }

    private func setIcon(_ image: UIImage, for id: UUID) {
        icons[id] = image
        if let data = image.pngData() { try? data.write(to: iconURL(id), options: .atomic) }
    }

    private func removeIcon(for id: UUID) {
        icons[id] = nil
        try? FileManager.default.removeItem(at: iconURL(id))
    }

    // MARK: Favicon fetching

    private func fetchIcon(for favorite: HomeFavorite) {
        let id = favorite.id
        let url = favorite.url
        Task { [weak self] in
            guard let image = await Self.downloadIcon(for: url) else { return }
            guard let self, self.items.contains(where: { $0.id == id && $0.url == url }) else { return }
            self.setIcon(image, for: id)
        }
    }

    nonisolated private static func downloadIcon(for pageURL: URL) async -> UIImage? {
        guard let host = pageURL.host, !host.isEmpty else { return nil }
        let scheme = pageURL.scheme ?? "https"
        let candidates = [
            "\(scheme)://\(host)/apple-touch-icon.png",
            "https://www.google.com/s2/favicons?domain=\(host)&sz=128",
            "\(scheme)://\(host)/favicon.ico"
        ].compactMap { URL(string: $0) }

        let session = URLSession(configuration: .ephemeral)
        for url in candidates {
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            guard let (data, response) = try? await session.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = UIImage(data: data),
                  image.size.width >= 16, image.size.height >= 16 else { continue }
            return downscale(image, maxSide: 128)
        }
        return nil
    }

    nonisolated private static func downscale(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxSide else { return image }
        let ratio = maxSide / longest
        let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    // MARK: Helpers

    /// "example.com" → https://example.com. Only http(s) addresses with a real host are accepted.
    static func normalizedURL(from text: String) -> URL? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(where: \.isWhitespace) else { return nil }
        if !t.contains("://") { t = "https://" + t }
        guard let url = URL(string: t),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, host.contains(".") || host.lowercased() == "localhost"
        else { return nil }
        return url
    }

    private static func cleanTitle(_ title: String, url: URL) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        var host = url.host ?? url.absoluteString
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    private static func siteKey(_ url: URL) -> String {
        var host = (url.host ?? "").lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = url.path
        if path.hasSuffix("/") { path.removeLast() }
        return host + path + (url.query.map { "?" + $0 } ?? "")
    }
}

// MARK: - Icon tile

/// Rounded glass tile with the site's favicon, or its first letter until one is available.
struct HomeFavoriteIcon: View {
    let title: String
    let url: URL?
    let image: UIImage?
    var side: CGFloat = 58

    private var letter: String {
        var host = url?.host ?? title
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return String(host.first ?? "•").uppercased()
    }

    var body: some View {
        RoundedRectangle(cornerRadius: side * 0.30, style: .continuous)
            .fill(Color.white.opacity(0.10))
            .frame(width: side, height: side)
            .overlay(
                RoundedRectangle(cornerRadius: side * 0.30, style: .continuous)
                    .stroke(Color.white.opacity(0.09), lineWidth: 1)
            )
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: side * 0.58, height: side * 0.58)
                        .clipShape(RoundedRectangle(cornerRadius: side * 0.13, style: .continuous))
                } else {
                    Text(letter)
                        .font(.system(size: side * 0.42, weight: .bold, design: .rounded))
                        .foregroundStyle(Design.signatureGradient)
                }
            }
            .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
    }
}

// MARK: - Home Screen section

struct HomeFavoritesSection: View {
    @ObservedObject private var store = HomeFavoritesStore.shared

    let onOpen: (URL) -> Void
    let onOpenInNewTab: (URL) -> Void
    let onOpenPrivate: (URL) -> Void

    @State private var editor: HomeFavoriteEditorTarget?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Favorites")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.white.opacity(0.5))
                .padding(.horizontal, 6)

            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(store.items) { favorite in
                    tile(favorite)
                }
                if !store.isFull { addTile }
            }
        }
        .sheet(item: $editor) { target in
            HomeFavoriteEditor(target: target)
        }
    }

    private func tile(_ favorite: HomeFavorite) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onOpen(favorite.url)
        } label: {
            VStack(spacing: 7) {
                HomeFavoriteIcon(title: favorite.title, url: favorite.url, image: store.icons[favorite.id])
                Text(favorite.title)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.8))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { onOpenInNewTab(favorite.url) } label: {
                Label("Open in New Tab", systemImage: "plus.square.on.square")
            }
            Button { onOpenPrivate(favorite.url) } label: {
                Label("Open in Private Tab", systemImage: "eyeglasses")
            }
            Button { UIPasteboard.general.string = favorite.url.absoluteString } label: {
                Label("Copy Link", systemImage: "doc.on.doc")
            }
            Divider()
            Button { editor = HomeFavoriteEditorTarget(favorite: favorite) } label: {
                Label("Edit", systemImage: "pencil")
            }
            Button { store.refreshIcon(id: favorite.id) } label: {
                Label("Refresh Icon", systemImage: "arrow.clockwise")
            }
            Button(role: .destructive) {
                withAnimation { store.remove(id: favorite.id) }
            } label: {
                Label("Remove", systemImage: "trash")
            }
        }
        .accessibilityLabel(favorite.title)
    }

    private var addTile: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            editor = HomeFavoriteEditorTarget(favorite: nil)
        } label: {
            VStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 58 * 0.30, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.22),
                                  style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                    .frame(width: 58, height: 58)
                    .overlay(
                        Image(systemName: "plus")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(.white.opacity(0.6))
                    )
                Text("Add")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.5))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add favorite")
    }
}

// MARK: - Add / edit sheet

struct HomeFavoriteEditorTarget: Identifiable {
    let id = UUID()
    /// nil = adding a new favorite.
    var favorite: HomeFavorite?
}

struct HomeFavoriteEditor: View {
    let target: HomeFavoriteEditorTarget

    @ObservedObject private var store = HomeFavoritesStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var urlText: String

    init(target: HomeFavoriteEditorTarget) {
        self.target = target
        _title = State(initialValue: target.favorite?.title ?? "")
        _urlText = State(initialValue: target.favorite?.url.absoluteString ?? "")
    }

    private var isEditing: Bool { target.favorite != nil }
    private var parsedURL: URL? { HomeFavoritesStore.normalizedURL(from: urlText) }
    private var isDuplicate: Bool {
        guard !isEditing, let url = parsedURL else { return false }
        return store.contains(url)
    }
    private var canSave: Bool { parsedURL != nil && !isDuplicate }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        HomeFavoriteIcon(
                            title: title,
                            url: parsedURL,
                            image: target.favorite.flatMap { store.icons[$0.id] },
                            side: 64
                        )
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                } footer: {
                    Text(isEditing ? "The icon is refreshed when the address changes."
                                   : "The site's icon is downloaded automatically.")
                        .frame(maxWidth: .infinity, alignment: .center)
                }

                Section("Title") {
                    TextField("Title", text: $title)
                        .autocorrectionDisabled()
                }

                Section {
                    TextField("https://example.com", text: $urlText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(size: 15, design: .monospaced))
                } header: {
                    Text("Address")
                } footer: {
                    if isDuplicate {
                        Text("This site is already in your favorites.").foregroundColor(.orange)
                    } else if !urlText.isEmpty && parsedURL == nil {
                        Text("Enter a valid web address (http or https).").foregroundColor(.orange)
                    }
                }
            }
            .navigationTitle(isEditing ? "Edit Favorite" : "New Favorite")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
    }

    private func save() {
        guard let url = parsedURL, canSave else { return }
        if let favorite = target.favorite {
            store.update(id: favorite.id, title: title, url: url)
        } else {
            store.add(title: title, url: url)
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss()
    }
}