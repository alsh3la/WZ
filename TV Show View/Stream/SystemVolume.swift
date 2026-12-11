//
//  SystemVolume.swift
//  Grim
//
//  Created by rs on 18/10/2026.
//


//
//  PlayerGestureHelpers.swift
//  System volume control for the stream player's swipe gesture.
//
//  MPVolumeView must be in the view hierarchy for its slider to move the system volume,
//  so StreamPlayerView embeds SystemVolumeBridge (1x1, invisible).
//

import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

@MainActor
enum SystemVolume {
    static weak var host: MPVolumeView?

    static var current: Float { AVAudioSession.sharedInstance().outputVolume }

    static func set(_ value: Float) {
        guard let slider = host?.subviews.compactMap({ $0 as? UISlider }).first else { return }
        slider.value = min(max(value, 0), 1)
    }
}

struct SystemVolumeBridge: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        v.alpha = 0.01
        v.isUserInteractionEnabled = false
        SystemVolume.host = v
        return v
    }

    func updateUIView(_ view: MPVolumeView, context: Context) { SystemVolume.host = view }
}