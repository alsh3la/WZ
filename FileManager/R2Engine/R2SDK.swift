//
//  R2SDK.swift
//  R2Engine
//
//  Public API facade.
//

import Foundation
import SwiftUI

public enum R2 {

    public static func engine() throws -> R2Engine {
        R2Engine(credentials: try R2AuthManager.shared.requireCredentials())
    }

    public static func buckets() throws -> R2BucketAPI {
        try R2BucketAPI(credentials: try R2AuthManager.shared.requireCredentials())
    }

    public static func signOut() { R2AuthManager.shared.signOut() }

    /// Self-contained screen: sign-in → bucket browser, with its own header (no
    /// NavigationStack required).
    /// - bottomInset: extra bottom space to reserve (0 when the host already reserves it).
    /// - onClose: shows a close button in the header (for sheets).
    public static func browserView(bottomInset: CGFloat = 0, onClose: (() -> Void)? = nil) -> AnyView {
        AnyView(R2BrowserView(auth: .shared, bottomInset: bottomInset, onClose: onClose))
    }
}
