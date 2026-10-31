//
//  StreamSubtitleOverlay.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//
//  StreamSubtitleOverlay.swift
//  Draws the stream player's current cue with the local VLC player's SubtitleOverlayView,
//  using the same saved style (size, colour, background, X / Y position).
//

import SwiftUI
import UIKit

struct StreamSubtitleOverlay: View {
    let text: String?
    /// Space kept free at the bottom (higher while the controls are showing).
    let bottomInset: CGFloat

    private let regionHeight: CGFloat = 130

    // Re-render when the style keys change, so the Display tab's preview and the player update live.
    @AppStorage("vlcSubFontSize") private var watchSize = 0
    @AppStorage("vlcSubFontColor") private var watchColor = 0
    @AppStorage("vlcSubBgOpacity") private var watchBg = 0
    @AppStorage("vlcSubPositionX") private var watchX = 0.5
    @AppStorage("vlcSubPositionY") private var watchY = 1.0

    var body: some View {
        let style = Style.load()
        GeometryReader { geo in
            let width = max(geo.size.width - 96, 120)
            let usableH = max(geo.size.height - regionHeight - bottomInset - 24, 1)
            let usableW = max(geo.size.width - width, 0)
            SubtitleOverlayRepresentable(text: text, style: style)
                .frame(width: width, height: regionHeight)
                .position(
                    x: width / 2 + (style.positionX * usableW),
                    y: 24 + regionHeight / 2 + (style.positionY * usableH)
                )
        }
        .allowsHitTesting(false)
    }

    /// Same UserDefaults keys the local VLC player writes.
    struct Style: Equatable {
        var fontSize: CGFloat
        var fontColorHex: Int
        var bgOpacity: Int
        var positionX: CGFloat   // 0 left ... 1 right (0.5 centred)
        var positionY: CGFloat   // 0 top ... 1 bottom

        static func load() -> Style {
            let d = UserDefaults.standard
            let pct = d.integer(forKey: "vlcSubFontSize")
            let pt: CGFloat
            switch pct {
            case 75:  pt = 14
            case 150: pt = 26
            case 200: pt = 34
            default:  pt = 20
            }
            let color = d.integer(forKey: "vlcSubFontColor")
            return Style(
                fontSize: pt,
                fontColorHex: color == 0 ? 0xFFFFFF : color,
                bgOpacity: d.integer(forKey: "vlcSubBgOpacity"),
                positionX: d.object(forKey: "vlcSubPositionX") != nil ? CGFloat(d.double(forKey: "vlcSubPositionX")) : 0.5,
                positionY: d.object(forKey: "vlcSubPositionY") != nil ? CGFloat(d.double(forKey: "vlcSubPositionY")) : 1.0
            )
        }
    }
}

private struct SubtitleOverlayRepresentable: UIViewRepresentable {
    let text: String?
    let style: StreamSubtitleOverlay.Style

    func makeUIView(context: Context) -> SubtitleOverlayView {
        let view = SubtitleOverlayView()
        apply(style, to: view)
        return view
    }

    func updateUIView(_ view: SubtitleOverlayView, context: Context) {
        apply(style, to: view)
        view.setText(text)
    }

    private func apply(_ style: StreamSubtitleOverlay.Style, to view: SubtitleOverlayView) {
        view.fontSize = style.fontSize
        view.fontColorHex = style.fontColorHex
        view.bgOpacity = style.bgOpacity
    }
}
