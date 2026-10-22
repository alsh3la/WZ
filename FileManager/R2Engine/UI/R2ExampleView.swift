//
//  R2ExampleView.swift
//  R2Engine
//
//  Minimal example: present the R2 browser as a sheet. The browser draws its own
//  header, so it is NOT wrapped in a NavigationView (that stacked a second bar).
//

import SwiftUI

public struct R2ExampleView: View {
    @State private var showR2 = false

    public init() {}

    public var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "icloud.fill")
                .font(.system(size: 60))
                .foregroundStyle(.tint)
            Text("Cloudflare R2 Browser Demo")
                .font(.title2.bold())
            Text("Sign in with an API token, access keys or Cloudflare OAuth, then upload, download, delete and copy presigned links.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Button {
                showR2 = true
            } label: {
                Text("Open R2 Browser")
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showR2) {
            R2.browserView(onClose: { showR2 = false })
        }
    }
}