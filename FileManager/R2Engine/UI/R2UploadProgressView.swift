//
//  R2UploadProgressView.swift
//  R2Engine
//
//  Progress card for in-flight uploads/downloads, with an optional Cancel.
//

import Foundation
import SwiftUI

public struct R2UploadProgressView: View {
    public let progress: Double
    public let message: String
    public var onCancel: (() -> Void)?

    public init(progress: Double, message: String = "Uploading…", onCancel: (() -> Void)? = nil) {
        self.progress = progress
        self.message = message
        self.onCancel = onCancel
    }

    public var body: some View {
        let clamped = min(max(progress, 0), 1)
        VStack(spacing: 8) {
            HStack {
                Text(message)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let onCancel {
                    Button("Cancel", role: .cancel, action: onCancel)
                        .font(.subheadline)
                }
            }
            if clamped > 0 {
                ProgressView(value: clamped).progressViewStyle(.linear)
            } else {
                ProgressView().progressViewStyle(.linear)   // indeterminate until bytes flow
            }
            Text(String(format: "%.0f%%", clamped * 100))
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding()
    }
}