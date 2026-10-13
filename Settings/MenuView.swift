//
//  MenuView.swift
//  Menu tab: entry point for app tools & settings.
//

import SwiftUI

// MARK: - Menu Route

enum MenuRoute: Hashable {
    case lyricsCorrector
    case tineyeSearch
    case ADM
    case photoExport
    case twitterSearch
    case videoManager
    case subDLTester
    case github
    case settings
}

// MARK: - TwitterViewController Wrapper

/// Bridges the UIKit-based TwitterViewController into SwiftUI.
private struct TwitterSearchView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> TwitterViewController {
        TwitterViewController()
    }

    func updateUIViewController(_ uiViewController: TwitterViewController, context: Context) {
        // No dynamic updates needed; the controller manages its own state.
    }
}

// MARK: - VideoManagerView

private struct VideoManagerView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UINavigationController {
        UINavigationController(rootViewController: VideoViewController())
    }
    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}
}

// MARK: - SubDLTesterView

/// Bridges the UIKit-based SubDLTestingViewController into SwiftUI.
private struct SubDLTesterView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UINavigationController {
        UINavigationController(rootViewController: SubDLTestingViewController())
    }
    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}
}

// MARK: - Swipe-Back Gesture Enabler

/// Hiding the navigation bar can silently disable UIKit's interactive
/// swipe-to-go-back gesture on some iOS versions since it's normally tied
/// to the (now-invisible) back button. This re-enables it explicitly so
/// swipe-to-exit keeps working even with the bar hidden.
private struct SwipeBackEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        DispatchQueue.main.async {
            uiViewController.parent?.navigationController?
                .interactivePopGestureRecognizer?.delegate = context.coordinator
            uiViewController.parent?.navigationController?
                .interactivePopGestureRecognizer?.isEnabled = true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

private extension View {
    /// Attaches the swipe-back enabler as an invisible background helper.
    func enableSwipeBack() -> some View {
        background(SwipeBackEnabler().frame(width: 0, height: 0))
    }
}

// MARK: - Row Model

/// One tool row's static content. Kept as data (rather than one bespoke
/// view per row) so the grouped section can insert dividers between
/// rows automatically and stay in sync if a row is added or reordered.
private struct MenuToolRow: Identifiable {
    let id: MenuRoute
    let icon: String
    let title: String
    let subtitle: String
    let accent: KeyPath<MenuAccentPalette, MenuAccentColors>
}

// MARK: - Menu View

struct MenuView: View {
    @Binding var path: NavigationPath
    var bottomInset: CGFloat = 0
    var tokens: MenuTokenProviding = DefaultMenuTokens()
    /// App-wide download engine (shared with the Browser tab).
    var downloadEngine: MultipartDownloadEngine? = nil

    @StateObject private var settingsStore = AppSettingsStore.shared
    @AppStorage("Menu.toolsCollapsed") private var toolsCollapsed = false
    @AppStorage("Menu.generalCollapsed") private var generalCollapsed = false

    private let toolRows: [MenuToolRow] = [
        .init(id: .lyricsCorrector, icon: "waveform", title: "Lyrics Timestamp Corrector",
              subtitle: "Upload & correct synced lyrics", accent: \.purple),
        .init(id: .tineyeSearch, icon: "arrow.2.squarepath", title: "Reverse Search",
              subtitle: "Reverse image search with save", accent: \.teal),
        .init(id: .ADM, icon: "arrow.down.circle", title: "ADM",
              subtitle: "Advanced download manager", accent: \.blue),
        .init(id: .photoExport, icon: "photo.on.rectangle.angled", title: "Export Photos",
              subtitle: "Back up your library to a ZIP", accent: \.coral),
        .init(id: .twitterSearch, icon: "magnifyingglass", title: "Twitter Search",
              subtitle: "Search tweets via TwitterAPI.io", accent: \.pink),
        .init(id: .videoManager, icon: "play.rectangle.on.rectangle", title: "Video Cleaner",
              subtitle: "Clean Local Videos", accent: \.amber),
        .init(id: .subDLTester, icon: "captions.bubble", title: "Subtitles",
              subtitle: "Search & download via SubDL", accent: \.teal),
        .init(id: .github, icon: "arrow.up.to.line", title: "RS GitHub",
              subtitle: "Releases, clones & update Gist", accent: \.purple),
    ]

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                    header

                    collapsibleSection("Tools", collapsed: $toolsCollapsed) {
                        MenuGroupedSection {
                            ForEach(Array(toolRows.enumerated()), id: \.element.id) { index, row in
                                menuLink(row)
                                if index < toolRows.count - 1 {
                                    MenuRowDivider()
                                }
                            }
                        }
                    }

                    collapsibleSection("General", collapsed: $generalCollapsed) {
                        MenuGroupedSection {
                            menuLink(MenuToolRow(id: .settings, icon: "gearshape",
                                                  title: "Settings",
                                                  subtitle: "Profile picture & background",
                                                  accent: \.neutral))
                        }
                    }

                    // Additional sections go here as the app grows
                }
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .menuScreenBackground(image: settingsStore.backgroundImage)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: MenuRoute.self) { route in
                destination(for: route)
            }
        }
        .menuTokens(tokens)
    }

    // MARK: Collapsible Section

    private func collapsibleSection<Content: View>(
        _ title: String,
        collapsed: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.22)) { collapsed.wrappedValue.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text(title).menuSectionHeaderStyle()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(tokens.colors.textSecondary)
                        .rotationEffect(.degrees(collapsed.wrappedValue ? -90 : 0))
                        .padding(.trailing, 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !collapsed.wrappedValue {
                content()
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    // MARK: Header

    /// Large-title header (eyebrow + "Menu") with the profile avatar as a
    /// bare corner icon — its only job is to open Settings, so it carries
    /// no duplicate title/subtitle text of its own.
    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text("MENU · TOOLS")
                    .font(tokens.typography.eyebrow)
                    .tracking(tokens.typography.eyebrowTracking)
                    .foregroundStyle(
                        LinearGradient(
                            colors: tokens.colors.eyebrowGradient,
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                Text("Menu")
                    .font(tokens.typography.largeTitle)
                    .foregroundColor(tokens.colors.textPrimary)
            }

            Spacer()

            NavigationLink(value: MenuRoute.settings) {
                HStack(spacing: 8) {
                    if !settingsStore.userName.isEmpty {
                        Text(settingsStore.userName)
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.textSecondary)
                    }
                    headerAvatar
                }
            }
            .buttonStyle(PressableRowStyle())
        }
        .padding(.top, 4)
    }

    private var headerAvatar: some View {
        Group {
            if let image = settingsStore.profileImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Circle().fill(tokens.colors.groupBackground)
                    Image(systemName: "person.fill")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(tokens.colors.textSecondary)
                }
            }
        }
        .frame(width: 36, height: 36)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(tokens.colors.divider, lineWidth: 0.5))
    }

    // MARK: Row Builder

    private func menuLink(_ row: MenuToolRow) -> some View {
        NavigationLink(value: row.id) {
            MenuRow(icon: row.icon, title: row.title, subtitle: row.subtitle, accent: row.accent)
        }
        .buttonStyle(PressableRowStyle())
    }

    // MARK: Destinations

    @ViewBuilder
    private func destination(for route: MenuRoute) -> some View {
        switch route {
        case .lyricsCorrector:
            LyricsCorrectorHostView()
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: bottomInset)
                }
                .toolbar(.hidden, for: .navigationBar)
                .enableSwipeBack()

        case .tineyeSearch:
            ReverseImageSearchView()
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: bottomInset)
                }
                .toolbar(.hidden, for: .navigationBar)
                .enableSwipeBack()

        case .ADM:
            DownloadManagerView(engine: downloadEngine ?? MultipartDownloadEngine(partCount: 4))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Color(red: 0.04, green: 0.04, blue: 0.06).ignoresSafeArea())
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: bottomInset)
                }
                .toolbar(.hidden, for: .navigationBar)
                .enableSwipeBack()

        case .photoExport:
            // Uses a native nav bar (title + back button) to match the
            // Export Photos mock, unlike the other hidden-bar routes.
            PhotoExportView()
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: bottomInset)
                }

        case .twitterSearch:
            // TwitterViewController has its own UINavigationItem (search bar,
            // title), so it uses a native nav bar like Photo Export rather
            // than a hidden one.
            TwitterSearchView()
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: bottomInset)
                }

        case .videoManager:
            VideoManagerView()
                .ignoresSafeArea()
                .safeAreaInset(edge: .bottom) { Color.clear.frame(height: bottomInset) }
                .toolbar(.hidden, for: .navigationBar)
                .enableSwipeBack()

        case .subDLTester:
            SubDLTesterView()
                .ignoresSafeArea()
                .safeAreaInset(edge: .bottom) { Color.clear.frame(height: bottomInset) }
                .toolbar(.hidden, for: .navigationBar)
                .enableSwipeBack()

        case .github:
            // Native nav bar (Back button), same as Settings.
            GitHubUploaderView()
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: bottomInset)
                }

        case .settings:
            // Native nav bar so the standard back button/title are visible.
            SettingsView(settingsStore: settingsStore)
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: bottomInset)
                }
        }
    }
}

// MARK: - Menu Row

private struct MenuRow: View {
    @Environment(\.menuTokens) private var tokens
    let icon: String
    let title: String
    let subtitle: String
    let accent: KeyPath<MenuAccentPalette, MenuAccentColors>

    var body: some View {
        let accentColors = tokens.colors.accents[keyPath: accent]

        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: tokens.radii.iconBadge, style: .continuous)
                    .fill(accentColors.background)
                    .frame(width: 32, height: 32)

                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(accentColors.foreground)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)

                Text(subtitle)
                    .font(tokens.typography.subtitle)
                    .foregroundColor(tokens.colors.textSecondary)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tokens.colors.chevron)
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
        .contentShape(Rectangle())
    }
}
