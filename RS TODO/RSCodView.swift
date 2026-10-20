//
//  RSCodView.swift
//  SwiftUI host for the UIKit RScod screen (RScod.swift). Used by the "more" tab
//  in MainTab.swift in place of FocusTimerView.
//

import SwiftUI
import UIKit

private struct RSCodHost: UIViewControllerRepresentable {
    /// Floating tab bar height. Applied as a UIKit safe-area inset (not by shrinking
    /// the host), so the gradient and list run behind the tab bar with no black gap.
    var bottomInset: CGFloat

    func makeUIViewController(context: Context) -> UINavigationController {
        let nav = UINavigationController(rootViewController: RSCodViewController())
        nav.view.backgroundColor = .clear
        nav.overrideUserInterfaceStyle = .dark
        nav.additionalSafeAreaInsets.bottom = bottomInset
        return nav
    }

    func updateUIViewController(_ nav: UINavigationController, context: Context) {
        if nav.additionalSafeAreaInsets.bottom != bottomInset {
            nav.additionalSafeAreaInsets.bottom = bottomInset
        }
    }
}

struct RSCodView: View {
    var bottomInset: CGFloat = 0

    var body: some View {
        RSCodHost(bottomInset: bottomInset)
            .ignoresSafeArea(.container, edges: [.top, .bottom]) // top too: gradient runs under the status bar (no black strip)
            .background(Color.black.ignoresSafeArea())
    }
}
