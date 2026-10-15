//
//  AppSettingsStore.swift
//  Persists the user's profile picture and custom Menu background image
//  to disk so both survive app relaunches. Shared between MenuView and
//  SettingsView so a change in one is reflected in the other immediately.
//

import SwiftUI

// MARK: - Settings Import

/// Shape of the JSON used to back up / restore Profile, Avatar and
/// Background from a URL or a file picked from the Files app.
/// Example:
/// {
///   "userName": "Mo",
///   "avatarURL": "https://example.com/avatar.jpg",
///   "backgroundURL": "https://example.com/background.jpg"
/// }
struct SettingsImportPayload: Decodable {
    let userName: String?
    let avatarURL: String?
    let backgroundURL: String?
}

enum SettingsImportError: LocalizedError {
    case invalidURL
    case invalidJSON
    case networkFailure
    case invalidImageData

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "That's not a valid URL."
        case .invalidJSON: return "The file isn't valid settings JSON."
        case .networkFailure: return "Couldn't download the file. Check your connection."
        case .invalidImageData: return "One of the image URLs didn't return a usable image."
        }
    }
}

final class AppSettingsStore: ObservableObject {
    static let shared = AppSettingsStore()

    @Published private(set) var profileImage: UIImage?
    @Published private(set) var backgroundImage: UIImage?
    @Published private(set) var userName: String
    /// Whether the custom background image (if any) also shows on the
    /// Game Hub screen, or just Menu/Settings. Defaults to true so
    /// existing behavior doesn't change for anyone who already set one.
    @Published private(set) var showBackgroundOnGameHub: Bool

    private let profileImageURL: URL
    private let backgroundImageURL: URL
    private let userNameDefaultsKey = "AppSettingsStore.userName"
    private let showBackgroundOnGameHubDefaultsKey = "AppSettingsStore.showBackgroundOnGameHub"

    private init() {
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AppSettings", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        profileImageURL = dir.appendingPathComponent("profile.jpg")
        backgroundImageURL = dir.appendingPathComponent("background.jpg")

        profileImage = UIImage(contentsOfFile: profileImageURL.path)
        backgroundImage = UIImage(contentsOfFile: backgroundImageURL.path)
        userName = UserDefaults.standard.string(forKey: "AppSettingsStore.userName") ?? ""
        showBackgroundOnGameHub = UserDefaults.standard.object(forKey: showBackgroundOnGameHubDefaultsKey) as? Bool ?? true
    }

    /// Re-reads images and preferences from disk / UserDefaults. Call on the main
    /// thread after a full-backup restore so the UI reflects the restored data.
    func reloadFromDisk() {
        profileImage = UIImage(contentsOfFile: profileImageURL.path)
        backgroundImage = UIImage(contentsOfFile: backgroundImageURL.path)
        userName = UserDefaults.standard.string(forKey: userNameDefaultsKey) ?? ""
        showBackgroundOnGameHub = UserDefaults.standard.object(forKey: showBackgroundOnGameHubDefaultsKey) as? Bool ?? true
    }

    func setProfileImage(_ image: UIImage) {
        // Downsized before it ever reaches `profileImage` or disk.
        // profileImage/backgroundImage are @Published on a shared
        // singleton, so every unrelated update (typing a name, etc.)
        // re-touches whatever's in them — a full-resolution photo (from
        // Photos, or downloaded via JSON import) sitting there is exactly
        // what could turn "type a character" into "decode a huge image
        // on the main thread" and look like the whole screen freezing.
        let capped = Self.downsized(image, maxDimension: 1600)
        profileImage = capped
        write(capped, to: profileImageURL)
    }

    func clearProfileImage() {
        profileImage = nil
        try? FileManager.default.removeItem(at: profileImageURL)
    }

    func setBackgroundImage(_ image: UIImage) {
        let capped = Self.downsized(image, maxDimension: 1600)
        backgroundImage = capped
        write(capped, to: backgroundImageURL)
    }

    func clearBackgroundImage() {
        backgroundImage = nil
        try? FileManager.default.removeItem(at: backgroundImageURL)
    }

    func setUserName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        userName = trimmed
        UserDefaults.standard.set(trimmed, forKey: userNameDefaultsKey)
    }

    func setShowBackgroundOnGameHub(_ show: Bool) {
        showBackgroundOnGameHub = show
        UserDefaults.standard.set(show, forKey: showBackgroundOnGameHubDefaultsKey)
    }

    private func write(_ image: UIImage, to url: URL) {
        guard let data = image.jpegData(compressionQuality: 0.85) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func downsized(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let longestSide = max(size.width, size.height)
        guard longestSide > maxDimension else { return image }

        let scale = maxDimension / longestSide
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }

    // MARK: Import

    /// Downloads and decodes a settings JSON document from a remote URL,
    /// then applies it.
    func importSettings(fromRemoteJSON urlString: String) async throws {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme != nil else {
            throw SettingsImportError.invalidURL
        }
        let data: Data
        do {
            (data, _) = try await URLSession.shared.data(from: url)
        } catch {
            throw SettingsImportError.networkFailure
        }
        try await importSettings(fromJSONData: data)
    }

    /// Decodes a settings JSON document already on disk (e.g. picked via
    /// the Files app / a document picker), then applies it.
    func importSettings(fromLocalFile fileURL: URL) async throws {
        let needsSecurityScope = fileURL.startAccessingSecurityScopedResource()
        defer { if needsSecurityScope { fileURL.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: fileURL)
        try await importSettings(fromJSONData: data)
    }

    /// Decodes raw JSON data and applies the resulting payload: sets the
    /// user name directly, and downloads/applies the avatar and
    /// background images if their URLs are present and valid.
    private func importSettings(fromJSONData data: Data) async throws {
        let payload: SettingsImportPayload
        do {
            payload = try JSONDecoder().decode(SettingsImportPayload.self, from: data)
        } catch {
            throw SettingsImportError.invalidJSON
        }

        if let name = payload.userName {
            await MainActor.run { self.setUserName(name) }
        }

        if let avatarURLString = payload.avatarURL, !avatarURLString.isEmpty {
            let image = try await Self.downloadImage(from: avatarURLString)
            await MainActor.run { self.setProfileImage(image) }
        }

        if let backgroundURLString = payload.backgroundURL, !backgroundURLString.isEmpty {
            let image = try await Self.downloadImage(from: backgroundURLString)
            await MainActor.run { self.setBackgroundImage(image) }
        }
    }

    private static func downloadImage(from urlString: String) async throws -> UIImage {
        guard let url = URL(string: urlString) else { throw SettingsImportError.invalidURL }
        let data: Data
        do {
            (data, _) = try await URLSession.shared.data(from: url)
        } catch {
            throw SettingsImportError.networkFailure
        }
        guard let image = UIImage(data: data) else { throw SettingsImportError.invalidImageData }
        return image
    }
}
