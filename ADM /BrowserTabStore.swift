//
//  BrowserTabStore.swift
//  Grim
//
//  Per-tab files that let the browser reopen exactly where it was:
//   • thumbnails + favicons  → Caches (cheap to lose, regenerated on visit)
//   • WKWebView.interactionState → Application Support (back/forward list,
//     scroll position, zoom and form data, as WebKit records them)
//
//  Only normal tabs are ever written. Private tabs keep their state in memory.
//

import UIKit

enum BrowserTabStore {
    private static let queue = DispatchQueue(label: "\(Bundle.main.bundleIdentifier ?? "Com.RS.Grrim").browser.tabstore", qos: .utility)

    private static func folder(_ name: String, in base: FileManager.SearchPathDirectory) -> URL {
        let url = FileManager.default.urls(for: base, in: .userDomainMask)[0]
            .appendingPathComponent("BrowserTabs/\(name)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static let thumbs = folder("thumbs", in: .cachesDirectory)
    private static let icons = folder("icons", in: .cachesDirectory)
    private static let states = folder("state", in: .applicationSupportDirectory)

    private static func file(_ dir: URL, _ id: UUID, _ ext: String) -> URL {
        dir.appendingPathComponent(id.uuidString).appendingPathExtension(ext)
    }

    // MARK: Thumbnails & icons

    static func saveSnapshot(_ image: UIImage, id: UUID) {
        guard let data = image.jpegData(compressionQuality: 0.6) else { return }
        queue.async { try? data.write(to: file(thumbs, id, "jpg"), options: .atomic) }
    }

    static func snapshot(id: UUID) -> UIImage? {
        UIImage(contentsOfFile: file(thumbs, id, "jpg").path)
    }

    static func saveFavicon(_ image: UIImage, id: UUID) {
        guard let data = image.pngData() else { return }
        queue.async { try? data.write(to: file(icons, id, "png"), options: .atomic) }
    }

    static func favicon(id: UUID) -> UIImage? {
        UIImage(contentsOfFile: file(icons, id, "png").path)
    }

    // MARK: Interaction state

    static func saveState(_ data: Data, id: UUID) {
        queue.async { try? data.write(to: file(states, id, "state"), options: .atomic) }
    }

    static func state(id: UUID) -> Data? {
        // Wait for any queued write of this tab, so a quick switch reads the newest state.
        queue.sync { try? Data(contentsOf: file(states, id, "state")) }
    }

    /// Forgets saved form data / scroll / history (used by the Cleaner).
    static func clearStates() {
        queue.async {
            let fm = FileManager.default
            for f in (try? fm.contentsOfDirectory(at: states, includingPropertiesForKeys: nil)) ?? [] {
                try? fm.removeItem(at: f)
            }
        }
    }

    // MARK: Housekeeping

    static func remove(id: UUID) {
        queue.async {
            try? FileManager.default.removeItem(at: file(thumbs, id, "jpg"))
            try? FileManager.default.removeItem(at: file(icons, id, "png"))
            try? FileManager.default.removeItem(at: file(states, id, "state"))
        }
    }

    /// Deletes files that belong to tabs that no longer exist.
    static func prune(keeping ids: Set<UUID>) {
        queue.async {
            let fm = FileManager.default
            for dir in [thumbs, icons, states] {
                for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                    let stem = f.deletingPathExtension().lastPathComponent
                    if let id = UUID(uuidString: stem), ids.contains(id) { continue }
                    try? fm.removeItem(at: f)
                }
            }
        }
    }
}
