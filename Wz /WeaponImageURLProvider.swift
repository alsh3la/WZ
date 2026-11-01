//
//  WeaponImageURLProvider.swift
//  Grim
//
//  Created by rs on 25/07/2026.
//


//
//  WeaponImageService.swift
//  COREML
//
//  Fetches and caches weapon artwork for WeaponCategory.swift's WeaponMeta models.
//  Source CDN: img.wzstats.gg (same host wzstats.gg/warzone/meta/resurgence uses).
//

import SwiftUI

// MARK: - URL Builder

enum WeaponImageURLProvider {
    /// wzstats serves weapon art at img.wzstats.gg/{slug}_version{N}/gunDisplayLoadouts.
    /// The version number is per-weapon and changes whenever they re-render the asset,
    /// so this is a best-effort map for the weapons currently in metaWeapons. Anything
    /// not listed here falls back to "_version1", then the loader retries unversioned
    /// (some slugs, like "kar98k", are served with no version suffix at all).
    private static let knownVersions: [String: Int] = [
        "fg42": 1,
        "vst": 1,
        "ds20-mirage": 4,
        "rev-46": 2,
        "mk35-isr": 1,
        "ryden-45k": 5,
        "vs-recon": 4,
        "hawker-hx": 3
    ]

    /// Ordered candidate URLs to try for a given weapon slug, most-likely-correct first.
    static func candidateURLs(forSlug slug: String) -> [URL] {
        var urls: [URL] = []

        if let version = knownVersions[slug],
           let versioned = URL(string: "https://img.wzstats.gg/\(slug)_version\(version)/gunDisplayLoadouts") {
            urls.append(versioned)
        }

        // Unversioned fallback (matches e.g. kar98k's real CDN path)
        if let unversioned = URL(string: "https://img.wzstats.gg/\(slug)/gunDisplayLoadouts") {
            urls.append(unversioned)
        }

        // Generic version1 fallback for anything not in the known map
        if knownVersions[slug] == nil,
           let versioned1 = URL(string: "https://img.wzstats.gg/\(slug)_version1/gunDisplayLoadouts") {
            urls.append(versioned1)
        }

        return urls
    }
}

// MARK: - Background Removal

/// Weapon renders from img.wzstats.gg come with a flat (usually gray/white) studio
/// background baked into the image rather than an alpha channel. This strips it out
/// so the artwork sits cleanly on whatever card/background the app uses.
///
/// Approach: flood-fill outward from the four corners, treating any pixel within
/// `tolerance` of the sampled corner color as background and erasing it. Flood-fill
/// (rather than a global color threshold) means pixels on the gun itself that happen
/// to share a similar color are left alone, as long as they aren't connected to the
/// outer background region.
extension UIImage {
    func removingBackground(tolerance: CGFloat = 0.09) -> UIImage {
        guard let cgImage = self.cgImage else { return self }

        let width = cgImage.width
        let height = cgImage.height
        guard width > 1, height > 1 else { return self }

        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * width
        var rawData = [UInt8](repeating: 0, count: height * bytesPerRow)

        guard let context = CGContext(
            data: &rawData,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return self }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        @inline(__always) func pixelIndex(_ x: Int, _ y: Int) -> Int {
            (y * width + x) * bytesPerPixel
        }

        @inline(__always) func color(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let i = pixelIndex(x, y)
            return (Int(rawData[i]), Int(rawData[i + 1]), Int(rawData[i + 2]))
        }

        let maxDelta = Int(tolerance * 255)

        @inline(__always) func isBackground(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Bool {
            abs(a.0 - b.0) <= maxDelta && abs(a.1 - b.1) <= maxDelta && abs(a.2 - b.2) <= maxDelta
        }

        let corners = [(0, 0), (width - 1, 0), (0, height - 1), (width - 1, height - 1)]
        let cornerColors = corners.map { color($0.0, $0.1) }
        let refColor = (
            cornerColors.map(\.0).reduce(0, +) / cornerColors.count,
            cornerColors.map(\.1).reduce(0, +) / cornerColors.count,
            cornerColors.map(\.2).reduce(0, +) / cornerColors.count
        )

        var visited = [Bool](repeating: false, count: width * height)
        var stack = corners

        while let (x, y) = stack.popLast() {
            let idx = y * width + x
            if visited[idx] { continue }
            visited[idx] = true

            guard isBackground(color(x, y), refColor) else { continue }

            let i = pixelIndex(x, y)
            rawData[i] = 0
            rawData[i + 1] = 0
            rawData[i + 2] = 0
            rawData[i + 3] = 0

            if x > 0 { stack.append((x - 1, y)) }
            if x < width - 1 { stack.append((x + 1, y)) }
            if y > 0 { stack.append((x, y - 1)) }
            if y < height - 1 { stack.append((x, y + 1)) }
        }

        guard let outputCGImage = context.makeImage() else { return self }
        return UIImage(cgImage: outputCGImage, scale: self.scale, orientation: self.imageOrientation)
    }
}

// MARK: - Cache

/// Two-tier (memory + disk) cache so weapon art only gets fetched once per app install,
/// then reused instantly across the list, detail view, and re-launches.
actor WeaponImageCache {
    static let shared = WeaponImageCache()

    private let memoryCache = NSCache<NSString, UIImage>()
    private let diskDirectory: URL

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        diskDirectory = caches.appendingPathComponent("WeaponImages", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
    }

    func image(forSlug slug: String) async -> UIImage? {
        let key = slug as NSString

        if let cached = memoryCache.object(forKey: key) {
            return cached
        }

        if let diskImage = loadFromDisk(slug: slug) {
            memoryCache.setObject(diskImage, forKey: key)
            return diskImage
        }

        guard let downloaded = await download(slug: slug) else { return nil }
        memoryCache.setObject(downloaded, forKey: key)
        saveToDisk(image: downloaded, slug: slug)
        return downloaded
    }

    private func download(slug: String) async -> UIImage? {
        for url in WeaponImageURLProvider.candidateURLs(forSlug: slug) {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    continue
                }
                if let image = UIImage(data: data) {
                    return image.removingBackground()
                }
            } catch {
                continue
            }
        }
        return nil
    }

    private func diskPath(for slug: String) -> URL {
        diskDirectory.appendingPathComponent("\(slug).png")
    }

    private func loadFromDisk(slug: String) -> UIImage? {
        let path = diskPath(for: slug)
        guard let data = try? Data(contentsOf: path) else { return nil }
        return UIImage(data: data)
    }

    private func saveToDisk(image: UIImage, slug: String) {
        guard let data = image.pngData() else { return }
        try? data.write(to: diskPath(for: slug))
    }

    func clearAll() {
        memoryCache.removeAllObjects()
        try? FileManager.default.removeItem(at: diskDirectory)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
    }
}

// MARK: - SwiftUI View

/// Drop-in weapon artwork view with loading state and a graceful icon fallback.
/// Usage: WeaponImageView(slug: weapon.imageUrl, tint: weapon.tier.color)
struct WeaponImageView: View {
    let slug: String
    var tint: Color = .gray
    var cornerRadius: CGFloat = 12

    @State private var uiImage: UIImage?
    @State private var didFail = false

    var body: some View {
        ZStack {
            if let uiImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else if didFail {
                Image(systemName: "crosshairs")
                    .font(.system(size: 28))
                    .foregroundColor(tint.opacity(0.6))
            } else {
                ProgressView()
                    .tint(tint)
            }
        }
        .task(id: slug) {
            uiImage = nil
            didFail = false
            let result = await WeaponImageCache.shared.image(forSlug: slug)
            if let result {
                uiImage = result
            } else {
                didFail = true
            }
        }
    }
}
