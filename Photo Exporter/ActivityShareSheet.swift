//
//  ActivityShareSheet.swift
//  Grim
//
//  Photo Export: thin wrapper to hand finished ZIP parts to the system
//  share sheet, reporting whether the share actually completed.
//

import SwiftUI
import UIKit

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    /// Called with true when the user finished sharing (AirDrop sent, saved
    /// to Files...), false when they dismissed the sheet.
    var onComplete: ((Bool) -> Void)?

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in
            onComplete?(completed)
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
