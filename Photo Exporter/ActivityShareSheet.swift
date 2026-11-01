//
//  ActivityShareSheet.swift
//  Grim
//
//  Created by rs on 30/07/2026.
//


//
//  ActivityShareSheet.swift
//  Photo Export: thin wrapper to hand finished ZIP parts to the system share sheet.
//

import SwiftUI
import UIKit

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
