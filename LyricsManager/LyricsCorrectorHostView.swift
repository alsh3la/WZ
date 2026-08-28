//
//  LyricsCorrectorHostView.swift
//  Wz
//
//  Created by rs on 25/07/2026.
//


//
//  LyricsCorrectorHostView.swift
//  Wz
//
//  Hosts the Lyrics Timestamp Corrector flow (Upload -> Player)
//  so it can be dropped into the "Menu" tab of MainAppView.
//
//  A small pill button (styled like the AR/EN language toggle) lets you
//  jump into the UIKit-based LRCEditorViewController ("Pro Editor
//  Workspace"); a nav-bar button on that screen brings you back.
//

import SwiftUI
import UIKit

struct LyricsCorrectorHostView: View {
    @StateObject private var audioManager = AudioManager()
    @State private var lyrics: [LyricLine] = []
    @State private var songTitle: String = ""
    @State private var artistName: String = ""
    @State private var showPlayer: Bool = false

    /// Which top-level workspace is currently visible. Backed by the shared
    /// `AppWorkspace` switcher defined in Theme.swift.
    @AppStorage("lc_active_workspace") private var workspaceRaw: String = AppWorkspace.corrector.rawValue

    private var activeWorkspace: Binding<AppWorkspace> {
        Binding(
            get: { AppWorkspace(rawValue: workspaceRaw) ?? .corrector },
            set: { workspaceRaw = $0.rawValue }
        )
    }

    /// Persisted app language (Arabic/English), stored as a raw string since
    /// AppStorage doesn't support enums directly.
    @AppStorage("lc_app_language") private var languageRaw: String = AppLanguage.ar.rawValue

    private var languageBinding: Binding<AppLanguage> {
        Binding(
            get: { AppLanguage(rawValue: languageRaw) ?? .ar },
            set: { languageRaw = $0.rawValue }
        )
    }

    var body: some View {
        Group {
            switch activeWorkspace.wrappedValue {
            case .corrector:
                correctorFlow
                    .overlay(alignment: .topLeading) {
                        workspaceToggleButton
                            .padding(.leading, 20)
                            .padding(.top, 8)
                    }
            case .proEditor:
                LRCEditorRepresentable {
                    activeWorkspace.wrappedValue = .corrector
                }
                .ignoresSafeArea(edges: .bottom)
            }
        }
        .environment(\.layoutDirection, languageBinding.wrappedValue.layoutDirection)
        .preferredColorScheme(.dark)
    }

    /// Pill button that jumps into the Pro Editor, styled to match the
    /// existing AR/EN language toggle pill.
    private var workspaceToggleButton: some View {
        Button {
            activeWorkspace.wrappedValue = .proEditor
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left.slash.chevron.right")
                Text(AppWorkspace.proEditor.label)
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Theme.textBright)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Theme.cardBg, in: Capsule())
            .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
        }
    }

    @ViewBuilder
    private var correctorFlow: some View {
        if showPlayer {
            PlayerView(
                audioManager: audioManager,
                lyrics: $lyrics,
                songTitle: songTitle,
                artistName: artistName,
                showPlayer: $showPlayer,
                language: languageBinding
            )
        } else {
            UploadView(
                audioManager: audioManager,
                lyrics: $lyrics,
                songTitle: $songTitle,
                artistName: $artistName,
                showPlayer: $showPlayer,
                language: languageBinding
            )
        }
    }
}

/// UIKit bridge so `LRCEditorViewController` can be dropped into this
/// SwiftUI flow. Wrapped in a `UINavigationController` so its `title`
/// ("Pro Editor Workspace") renders as a nav bar, with a leading button
/// that switches back to the Corrector flow.
private struct LRCEditorRepresentable: UIViewControllerRepresentable {
    var onSwitchToCorrector: () -> Void

    func makeUIViewController(context: Context) -> UINavigationController {
        let editor = LRCEditorViewController()
        let nav = UINavigationController(rootViewController: editor)
        nav.navigationBar.prefersLargeTitles = false

        editor.navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: AppWorkspace.corrector.label,
            style: .plain,
            target: context.coordinator,
            action: #selector(Coordinator.switchTapped)
        )
        return nav
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {
        // No dynamic state to push down from SwiftUI right now.
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onSwitchToCorrector: onSwitchToCorrector)
    }

    final class Coordinator: NSObject {
        private let onSwitchToCorrector: () -> Void

        init(onSwitchToCorrector: @escaping () -> Void) {
            self.onSwitchToCorrector = onSwitchToCorrector
        }

        @objc func switchTapped() {
            onSwitchToCorrector()
        }
    }
}
