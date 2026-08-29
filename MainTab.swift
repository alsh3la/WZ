//
//  MainAppView.swift
//  Main app screen: Inbox title bar + custom 5-icon tab bar with raised "+" button.
//

import SwiftUI

// MARK: - Tab Definition

enum MainTab: Int, CaseIterable {
    case inbox
    case perks
    case add
    case folder
    case menu

    var systemImage: String {
        switch self {
        case .inbox:  return "tray.fill"
        case .perks:  return "shield.lefthalf.filled"
        case .add:    return "plus"
        case .folder: return "folder.fill"
        case .menu:   return "line.horizontal.3"
        }
    }

    var label: String {
        switch self {
        case .inbox:  return "Inbox"
        case .perks:  return "Perks"
        case .add:    return ""
        case .folder: return "Library"
        case .menu:   return "Menu"
        }
    }
}

// MARK: - Tab Bar Height Measurement

/// Nested NavigationStacks (like the one inside WarzoneResurgenceMetaView) don't
/// reliably inherit an ancestor's `.safeAreaInset` reservation, so instead of
/// hoping that propagates, we measure the tab bar's actual rendered height here
/// and hand it directly to any tab content that needs to reserve scroll space for it.
private struct TabBarHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

// MARK: - Press Feedback

/// Tactile scale-down while held, spring back on release — applied to every
/// button in the tab bar so taps feel responsive, not just decorative.
private struct TabPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1.0)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

// MARK: - Main App View

struct MainAppView: View {
    @State private var selectedTab: MainTab = .inbox
    @State private var tabBarHeight: CGFloat = 100 // sensible fallback until measured
    @State private var addPulse: Bool = false
    @State private var menuPath = NavigationPath() // lets re-tapping the Menu icon pop back to MenuView's root
<<<<<<< HEAD
=======
    @State private var perksPath = NavigationPath() // lets re-tapping the Perks icon pop back to GameHubView's choice screen
>>>>>>> 33d4585 (2.0)
    @Namespace private var tabHighlight // drives the sliding selection pill between icons

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                Group {
                    switch selectedTab {
                    case .inbox:
                        // Central index: exported LRC files, internal notifications, updates
                        InboxView()

<<<<<<< HEAD
                    case .folder:
                        // Weapon meta library (from WeaponCategory.swift)
                        WarzoneResurgenceMetaView(bottomInset: tabBarHeight)

                    case .perks:
                        // Perks tier list (from PerkPackage.swift)
                        PerksTierListView()
                            .environmentObject(ThemeManager())
=======
                    case .perks:
                        // Choice screen between Perks tier list and Warzone meta
                        // (from PerkPackage.swift / WeaponCategory.swift)
                        GameHubView(path: $perksPath, bottomInset: tabBarHeight)
>>>>>>> 33d4585 (2.0)

                    case .menu:
                        // Menu: list of tools, e.g. Lyrics Timestamp Corrector (Upload + Player flow)
                        MenuView(path: $menuPath, bottomInset: tabBarHeight)

                    default:
                        VStack(spacing: 10) {
                            Spacer()

                            Image(systemName: "tray")
                                .font(.system(size: 40, weight: .light))
                                .foregroundColor(.gray.opacity(0.5))

                            Text("No items yet")
                                .font(.subheadline)
                                .foregroundColor(.gray)

                            Spacer()
                        }
                    }
                }
                .transition(.opacity)
            }
            .animation(.easeInOut(duration: 0.18), value: selectedTab)
        }
        .task {
            // Resolved once, up front, so it's already answered by the
            // time a background meta-alert scan needs to know whether it
            // can push a local notification.
            await LoadoutChangeMonitor.shared.requestNotificationPermissionIfNeeded()
        }
        .safeAreaInset(edge: .bottom) {
            customTabBar
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: TabBarHeightKey.self, value: geo.size.height)
                    }
                )
        }
        .onPreferenceChange(TabBarHeightKey.self) { height in
            if height > 0 { tabBarHeight = height }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: Custom Tab Bar

    private var customTabBar: some View {
        HStack(spacing: 2) {
            tabButton(.inbox)
            tabButton(.perks)
            addButton
            tabButton(.folder)
            tabButton(.menu)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .background(
            Capsule()
                .fill(Color(red: 0.11, green: 0.11, blue: 0.12))
                .overlay(
                    Capsule()
                        .stroke(
                            LinearGradient(
                                colors: [Color.white.opacity(0.16), Color.white.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                )
                .shadow(color: Color.black.opacity(0.45), radius: 18, y: 8)
        )
        // Floating: inset from the screen edges, and *not* ignoring the
        // bottom safe area — so the pill sits with a visible gap above the
        // home indicator instead of a bar flush against the bottom edge.
        .padding(.horizontal, 26)
        .padding(.bottom, 10)
    }

    private func tabButton(_ tab: MainTab) -> some View {
        let isSelected = selectedTab == tab

        return Button {
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.impactOccurred()

<<<<<<< HEAD
            if tab == .menu && isSelected {
                // Already on Menu: pop any pushed tool back to the Menu root.
                if !menuPath.isEmpty {
                    menuPath.removeLast(menuPath.count)
=======
            if isSelected {
                switch tab {
                case .menu:
                    // Already on Menu: pop any pushed tool back to the Menu root.
                    if !menuPath.isEmpty {
                        menuPath.removeLast(menuPath.count)
                    }
                case .perks:
                    // Already on Perks: pop back to the Perks/Warzone choice screen.
                    if !perksPath.isEmpty {
                        perksPath.removeLast(perksPath.count)
                    }
                default:
                    break
>>>>>>> 33d4585 (2.0)
                }
            } else {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.75)) {
                    selectedTab = tab
                }
            }
        } label: {
            Image(systemName: tab.systemImage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(isSelected ? .white : Color.gray.opacity(0.55))
                .scaleEffect(isSelected ? 1.08 : 1.0)
                .frame(width: 42, height: 42)
                .background {
                    if isSelected {
                        Circle()
                            .fill(Color.white.opacity(0.14))
                            // Same id across all four tabs — SwiftUI animates
                            // this shape sliding from the old tab's position
                            // to the new one instead of cross-fading in place.
                            .matchedGeometryEffect(id: "tabHighlight", in: tabHighlight)
                    }
                }
        }
        .buttonStyle(TabPressStyle())
        .frame(maxWidth: .infinity)
    }

    private var addButton: some View {
        Button {
            let generator = UIImpactFeedbackGenerator(style: .medium)
            generator.impactOccurred()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) {
                selectedTab = .add
                addPulse = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                addPulse = false
            }
            // TODO: present "new item" action
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 46, height: 46)
                .background(
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.blue, Color.blue.opacity(0.8)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .shadow(color: Color.blue.opacity(0.5), radius: addPulse ? 12 : 6, y: 3)
                )
                .scaleEffect(addPulse ? 1.12 : 1.0)
                .offset(y: -10)
        }
        .buttonStyle(TabPressStyle())
        .frame(maxWidth: .infinity)
    }
}
