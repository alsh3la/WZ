//
//  OrientationController.swift
//  Grim
//
//  Created by rs on 23/10/2026.
//


//
//  OrientationController.swift
//  Grim
//
//  Forces landscape while the player boots a stream, then hands control back.

import UIKit

enum OrientationController {
    /// What the app allows when the player is not open: the orientations listed in Info.plist,
    /// so installing the app delegate hook doesn't change any other screen.
    static var defaultMask: UIInterfaceOrientationMask {
        let info = Bundle.main
        let list = (UIDevice.current.userInterfaceIdiom == .pad
                    ? info.object(forInfoDictionaryKey: "UISupportedInterfaceOrientations~ipad") as? [String]
                    : nil)
            ?? info.object(forInfoDictionaryKey: "UISupportedInterfaceOrientations") as? [String]
            ?? []
        var mask: UIInterfaceOrientationMask = []
        for name in list {
            switch name {
            case "UIInterfaceOrientationPortrait": mask.insert(.portrait)
            case "UIInterfaceOrientationPortraitUpsideDown": mask.insert(.portraitUpsideDown)
            case "UIInterfaceOrientationLandscapeLeft": mask.insert(.landscapeLeft)
            case "UIInterfaceOrientationLandscapeRight": mask.insert(.landscapeRight)
            default: break
            }
        }
        return mask.isEmpty ? .allButUpsideDown : mask
    }

    /// Read by the app delegate. Changes only through the functions below.
    static var mask: UIInterfaceOrientationMask = defaultMask

    private static var locked = false
    private static var wasPortrait = true

    @MainActor static func lockLandscape() {
        guard !locked else { return }
        locked = true
        wasPortrait = activeScene?.interfaceOrientation.isPortrait ?? true
        mask = .landscape
        refresh()
        request(.landscape)
    }

    /// Initial boot is over. No rotation is requested; only the allowed set changes.
    @MainActor static func releaseAfterBoot() {
        guard locked else { return }
        mask = UserDefaults.standard.bool(forKey: "qrmzi.player.allowPortrait") ? defaultMask : .landscape
        refresh()
    }

    @MainActor static func restore() {
        guard locked else { return }
        locked = false
        mask = defaultMask
        refresh()
        if wasPortrait { request(.portrait) }
    }

    // MARK: Internals

    @MainActor private static var activeScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }

    /// Makes UIKit re-ask for the supported orientations (root and every presented controller).
    @MainActor private static func refresh() {
        var vc = activeScene?.keyWindow?.rootViewController
        while let current = vc {
            current.setNeedsUpdateOfSupportedInterfaceOrientations()
            vc = current.presentedViewController
        }
    }

    @MainActor private static func request(_ target: UIInterfaceOrientationMask) {
        activeScene?.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { _ in }
    }
}
