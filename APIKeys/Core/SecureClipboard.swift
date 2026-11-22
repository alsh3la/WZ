//
//  SecureClipboard.swift
//  Grim · API Keys
//
//  Copies text that expires. Keys are local-only (no Universal Clipboard) and gone after 60 s.
//

import UIKit
import UniformTypeIdentifiers

@MainActor
enum GSecureClipboard {
    static func copy(_ text: String, expiresIn seconds: TimeInterval = 60, localOnly: Bool = true) {
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: text]],
            options: [.localOnly: localOnly, .expirationDate: Date().addingTimeInterval(seconds)])
    }
}
