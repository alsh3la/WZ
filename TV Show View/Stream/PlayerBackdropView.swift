//
//  PlayerBackdropView.swift
//  Grim
//
//  Clear (unblurred, undimmed) TMDB backdrop shown inside the player while a stream is being
//  found / started, and whenever playback is paused. StreamPlayerView fades it in and out.
//

import SwiftUI
import UIKit

struct PlayerBackdropView: View {
    let url: URL?
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black   // opaque base: nothing flashes through while the image loads
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .transition(.opacity)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .task(id: url) {
            guard let url else { image = nil; return }
            let loaded = await PosterLoader.load(url.absoluteString)   // memory → disk → network
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) { image = loaded }
        }
    }
}
