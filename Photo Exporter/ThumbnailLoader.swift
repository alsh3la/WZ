//
//  ThumbnailLoader.swift
//  Grim
//
//  Created by rs on 29/11/2026.
//


//
//  PhotoThumbnails.swift
//  Grim
//
//  Photo Export: small async thumbnail loading plus the photo views used for
//  the hero stack, album covers, the live progress ring and part previews.
//

import Photos
import SwiftUI
import UIKit

// MARK: - Loader

@MainActor
final class ThumbnailLoader {
    static let shared = ThumbnailLoader()

    private let manager = PHCachingImageManager()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 300
    }

    func image(for asset: PHAsset, side: CGFloat) async -> UIImage? {
        let scale = UIScreen.main.scale
        let pixels = CGSize(width: side * scale, height: side * scale)
        let key = "\(asset.localIdentifier)|\(Int(pixels.width))" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat   // one callback
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true

        let image: UIImage? = await withCheckedContinuation { continuation in
            manager.requestImage(for: asset, targetSize: pixels, contentMode: .aspectFill, options: options) { image, _ in
                continuation.resume(returning: image)
            }
        }
        if let image { cache.setObject(image, forKey: key) }
        return image
    }

    static func asset(withID id: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    static func assets(withIDs ids: [String], limit: Int) -> [PHAsset] {
        let result = PHAsset.fetchAssets(withLocalIdentifiers: Array(ids.prefix(limit)), options: nil)
        return result.objects(at: IndexSet(0..<result.count))
    }

    /// Key photo of an album, or its newest item. "All Photos" uses the newest photo.
    static func coverAsset(for album: PhotoExportAlbum) -> PHAsset? {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 1
        guard let collection = album.assetCollection else {
            return PHAsset.fetchAssets(with: options).firstObject
        }
        if let key = PHAsset.fetchKeyAssets(in: collection, options: nil)?.firstObject {
            return key
        }
        return PHAsset.fetchAssets(in: collection, options: options).firstObject
    }
}

// MARK: - Single thumbnail

struct AssetThumbnail: View {
    let asset: PHAsset?
    var side: CGFloat = 80
    var cornerRadius: CGFloat = 14

    @State private var image: UIImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape.fill(
                LinearGradient(colors: [Color.white.opacity(0.10), Color.white.opacity(0.03)], startPoint: .top, endPoint: .bottom)
            )
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: side * 0.28))
                    .foregroundStyle(.white.opacity(0.25))
            }
            if asset?.mediaType == .video {
                Image(systemName: "play.fill")
                    .font(.system(size: max(side * 0.16, 9), weight: .bold))
                    .foregroundStyle(.white)
                    .padding(6)
                    .background(.black.opacity(0.35), in: Circle())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(6)
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.15), lineWidth: 1))
        .task(id: asset?.localIdentifier) {
            guard let asset else { image = nil; return }
            let loaded = await ThumbnailLoader.shared.image(for: asset, side: side)
            withAnimation(.easeOut(duration: 0.25)) { image = loaded }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Fanned photo stack

/// Up to five photos fanned like a hand of cards. Used in the hero.
struct PhotoFan: View {
    let assets: [PHAsset]
    var side: CGFloat = 92

    private let angles: [Double] = [-14, 8, -4, 13, 0]
    private let offsets: [CGSize] = [
        CGSize(width: -58, height: 8), CGSize(width: 56, height: 6),
        CGSize(width: -22, height: -6), CGSize(width: 26, height: -4), .zero
    ]

    var body: some View {
        ZStack {
            if assets.isEmpty {
                ForEach(0..<3, id: \.self) { index in
                    AssetThumbnail(asset: nil, side: side, cornerRadius: 18)
                        .rotationEffect(.degrees(angles[index]))
                        .offset(offsets[index])
                }
            } else {
                // Back to front, newest on top.
                ForEach(Array(assets.prefix(5).enumerated().reversed()), id: \.element.localIdentifier) { index, asset in
                    let slot = 4 - min(index, 4)
                    AssetThumbnail(asset: asset, side: side, cornerRadius: 18)
                        .rotationEffect(.degrees(angles[slot]))
                        .offset(offsets[slot])
                        .shadow(color: .black.opacity(0.45), radius: 10, y: 6)
                }
            }
        }
        .frame(height: side + 30)
        .animation(.spring(response: 0.5, dampingFraction: 0.75), value: assets.map(\.localIdentifier))
    }
}

// MARK: - Album cover

struct AlbumCover: View {
    let album: PhotoExportAlbum
    var side: CGFloat = 150

    @State private var cover: PHAsset?

    var body: some View {
        AssetThumbnail(asset: cover, side: side, cornerRadius: 20)
            .task(id: album.id) {
                cover = ThumbnailLoader.coverAsset(for: album)
            }
    }
}

// MARK: - Live thumbnail by ID

/// Thumbnail for an asset identifier (used in the progress ring).
struct AssetIDThumbnail: View {
    let assetID: String?
    var side: CGFloat
    var cornerRadius: CGFloat

    @State private var asset: PHAsset?

    var body: some View {
        AssetThumbnail(asset: asset, side: side, cornerRadius: cornerRadius)
            .id(asset?.localIdentifier)
            .transition(.asymmetric(insertion: .scale(scale: 0.85).combined(with: .opacity), removal: .opacity))
            .task(id: assetID) {
                asset = assetID.flatMap(ThumbnailLoader.asset(withID:))
            }
    }
}

/// Small overlapping row of thumbnails, e.g. what's inside a part.
struct ThumbnailStrip: View {
    let assetIDs: [String]
    var side: CGFloat = 34
    var limit = 4

    @State private var assets: [PHAsset] = []

    var body: some View {
        HStack(spacing: -side * 0.35) {
            ForEach(assets, id: \.localIdentifier) { asset in
                AssetThumbnail(asset: asset, side: side, cornerRadius: 9)
                    .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
            }
        }
        .task(id: assetIDs.prefix(limit).joined()) {
            assets = ThumbnailLoader.assets(withIDs: assetIDs, limit: limit)
        }
    }
}
