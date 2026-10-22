//
//  R2ShareSheet.swift
//  R2Engine
//
//  UIKit-bridged UIActivityViewController for downloaded files.
//

import Foundation
import SwiftUI
import UIKit

public struct R2ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    var onComplete: (() -> Void)?

    public init(items: [Any], onComplete: (() -> Void)? = nil) {
        self.items = items
        self.onComplete = onComplete
    }

    public func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.completionWithItemsHandler = { _, _, _, _ in onComplete?() }
        return vc
    }

    public func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}