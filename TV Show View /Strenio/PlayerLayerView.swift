//
//  PlayerLayerView.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//
//  PlayerSurface.swift
//  Plain UIView that VLC draws the stream's video into (PlaybackEngine.player).
//

import MobileVLCKit
import SwiftUI
import UIKit

struct PlayerSurface: UIViewRepresentable {
    let player: VLCMediaPlayer

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        player.drawable = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        if (player.drawable as? UIView) !== view { player.drawable = view }
    }

    static func dismantleUIView(_ view: UIView, coordinator: ()) {
        // The view is going away; don't leave VLC drawing into it.
    }
}
