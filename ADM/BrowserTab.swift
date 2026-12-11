//
//  BrowserTab.swift
//  Grim
//
//  Created by rs on 15/10/2026.
//


//
//  BrowserTab.swift
//  Grim
//
//  Created by rs on 29/07/2026.
//
//  Tab grid for BrowserDownloadView. The in-app browser keeps a single
//  shared WKWebView (see BrowserViewModel), so a "tab" here is just a
//  saved address/URL slot rather than its own live web view instance —
//  switching tabs reloads the shared web view with that slot's URL.
//
//  Incognito tabs run on a shared in-memory (non-persistent) data store.
//  Switching between a normal and an incognito tab rebuilds the web view
//  (a WKWebView's data store is fixed at creation).
//

import SwiftUI

// MARK: - Tab Model

struct BrowserTab: Identifiable, Equatable {
    /// Persisted across launches so each tab finds its saved thumbnail and state.
    var id: UUID = UUID()
    var url: URL? = nil
    /// Empty = a fresh tab that shows the Home Screen (BrowserHomeView).
    var addressText: String = ""
    /// Private tab: no history, no persisted cookies/cache, cookies never
    /// copied to the shared download cookie jar.
    var isIncognito: Bool = false
    /// Small in-memory thumbnail of the last rendered page. Never written to disk.
    var snapshot: UIImage? = nil
    /// Small in-memory site icon. Never written to disk.
    var favicon: UIImage? = nil
    /// WKWebView.interactionState (history, scroll, form data). Held in memory only
    /// for private tabs; normal tabs keep theirs on disk (BrowserTabStore).
    var interactionData: Data? = nil

    /// What to show on the tab card — the page's host if it's loaded one,
    /// otherwise the raw address text; an empty tab is labelled "Home".
    var displayTitle: String {
        if let host = url?.host, !host.isEmpty { return host }
        return addressText.isEmpty ? "Home" : addressText
    }

    // Images compared by identity so SwiftUI diffing stays cheap.
    static func == (lhs: BrowserTab, rhs: BrowserTab) -> Bool {
        lhs.id == rhs.id
            && lhs.url == rhs.url
            && lhs.addressText == rhs.addressText
            && lhs.isIncognito == rhs.isIncognito
            && lhs.snapshot === rhs.snapshot
            && lhs.favicon === rhs.favicon
    }
}

// MARK: - Tabs Grid

struct BrowserTabsView: View {
    @ObservedObject var viewModel: BrowserViewModel
    @Binding var isPresented: Bool
    /// Height of whatever the host draws over the bottom edge (the app's tab bar).
    /// The grid reserves this much so the last cards and the Clear All button stay visible.
    var bottomInset: CGFloat = 0
    /// Which group the grid is showing (normal vs private).
    @State private var showPrivate: Bool
    /// Tab the user just tapped: it zooms up and the rest recede before the grid closes.
    @State private var openingID: BrowserTab.ID?
    /// Flips on first appearance so the cards rise in one after another.
    @State private var appeared = false
    /// Confirmation before closing every tab in the current group.
    @State private var showClearConfirm = false
    /// Tab groups + search (BrowserEnhancements.swift). nil = all tabs.
    @ObservedObject private var extras = BrowserExtras.shared
    @State private var selectedGroup: TabGroup.ID?
    @State private var query = ""
    @State private var showNewGroup = false
    @State private var newGroupName = ""
    /// Tab to move into the group being created from its card's menu.
    @State private var tabForNewGroup: BrowserTab.ID?

    // Two big columns so the thumbnails read like Safari's tab cards.
    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
    private let spring = Animation.spring(response: 0.42, dampingFraction: 0.82)
    private static let sky = Color(red: 0.27, green: 0.55, blue: 1.0)

    init(viewModel: BrowserViewModel, isPresented: Binding<Bool>, bottomInset: CGFloat = 0) {
        self._viewModel = ObservedObject(wrappedValue: viewModel)
        self._isPresented = isPresented
        self.bottomInset = bottomInset
        self._showPrivate = State(initialValue: viewModel.activeTabIsIncognito)
    }

    private var visibleTabs: [BrowserTab] {
        var list = viewModel.tabs.filter { $0.isIncognito == showPrivate }
        if !showPrivate, let gid = selectedGroup {
            list = list.filter { extras.groupOfTab[$0.id] == gid }
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            list = list.filter { tab in
                tab.displayTitle.lowercased().contains(q)
                    || (tab.url?.absoluteString.lowercased().contains(q) ?? false)
                    || tab.addressText.lowercased().contains(q)
            }
        }
        return list
    }
    private var isFiltering: Bool {
        !query.trimmingCharacters(in: .whitespaces).isEmpty || (!showPrivate && selectedGroup != nil)
    }
    private var normalCount: Int { viewModel.tabs.filter { !$0.isIncognito }.count }
    private var privateCount: Int { viewModel.tabs.filter { $0.isIncognito }.count }

    var body: some View {
        NavigationStack {
            ZStack {
                (showPrivate ? Color(red: 0.04, green: 0.07, blue: 0.14) : Color.black)
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                if !showPrivate && (normalCount > 1 || !extras.tabGroups.isEmpty) {
                    groupBar
                }
                if visibleTabs.isEmpty {
                    emptyState
                        .frame(maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(Array(visibleTabs.enumerated()), id: \.element.id) { index, tab in
                                BrowserTabCard(
                                    tab: tab,
                                    isActive: tab.id == viewModel.activeTabID,
                                    isOpening: openingID == tab.id,
                                    othersOpening: openingID != nil && openingID != tab.id,
                                    group: tab.isIncognito ? nil : extras.group(of: tab.id),
                                    groups: tab.isIncognito ? [] : extras.tabGroups,
                                    onSelect: { open(tab) },
                                    onClose: {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        withAnimation(spring) { viewModel.closeTab(tab.id) }
                                    },
                                    onMove: { gid in
                                        UISelectionFeedbackGenerator().selectionChanged()
                                        withAnimation(spring) { extras.assign(tab.id, to: gid) }
                                    },
                                    onNewGroup: {
                                        tabForNewGroup = tab.id
                                        newGroupName = ""
                                        showNewGroup = true
                                    }
                                )
                                .transition(.asymmetric(
                                    insertion: .scale(scale: 0.8).combined(with: .opacity),
                                    removal: .scale(scale: 0.6).combined(with: .opacity)
                                ))
                                // Entrance: rise + scale + fade, staggered by position (capped).
                                .opacity(appeared ? 1 : 0)
                                .scaleEffect(appeared ? 1 : 0.88)
                                .offset(y: appeared ? 0 : 36)
                                .animation(
                                    .spring(response: 0.5, dampingFraction: 0.82)
                                        .delay(0.08 + Double(min(index, 8)) * 0.045),
                                    value: appeared
                                )
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 16)
                        // Room for the app tab bar + the Clear All pill, so the last row scrolls clear of both.
                        .padding(.bottom, 16 + totalBottomInset + 60)
                        // Grid reflows smoothly when tabs are added, closed or filtered.
                        .animation(spring, value: visibleTabs.map(\.id))
                    }
                }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search Tabs")
            .overlay(alignment: .bottom) {
                if !visibleTabs.isEmpty { clearAllBar }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { isPresented = false }
                }
                ToolbarItem(placement: .principal) {
                    Picker("", selection: $showPrivate) {
                        Text("Tabs \(normalCount)").tag(false)
                        Text("Private \(privateCount)").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        withAnimation(spring) {
                            let id = viewModel.newTab(incognito: showPrivate)
                            // A group is showing: the new tab joins it.
                            if !showPrivate, let gid = selectedGroup { extras.assign(id, to: gid) }
                        }
                        // Let the new card pop into the grid before the grid closes.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { isPresented = false }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .onAppear {
                viewModel.captureActiveSnapshot()
                appeared = true
            }
        }
        .preferredColorScheme(.dark)
        // Extend to the screen's bottom edge so `totalBottomInset` is exact whether or not
        // the host's safe-area inset propagates into this overlay.
        .ignoresSafeArea(.container, edges: .bottom)
        .alert("New Tab Group", isPresented: $showNewGroup) {
            TextField("Name", text: $newGroupName)
            Button("Create") {
                if let group = extras.addGroup(named: newGroupName) {
                    if let tab = tabForNewGroup { extras.assign(tab, to: group.id) }
                    withAnimation(spring) { selectedGroup = group.id }
                }
                tabForNewGroup = nil
            }
            Button("Cancel", role: .cancel) { tabForNewGroup = nil }
        } message: {
            Text("Group tabs by topic, like Work or Shopping.")
        }
        .confirmationDialog(
            showPrivate ? "Close all \(privateCount) private tabs?" : "Close all \(normalCount) tabs?",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button(showPrivate ? "Close All Private Tabs" : "Close All Tabs", role: .destructive) {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                withAnimation(spring) { viewModel.closeAllTabs(incognito: showPrivate) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(showPrivate
                 ? "Private browsing data for this session will be discarded."
                 : "A fresh tab will open so the browser is never empty.")
        }
    }

    /// App tab bar height plus the device's home-indicator inset.
    private var totalBottomInset: CGFloat {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
        return bottomInset + (window?.safeAreaInsets.bottom ?? 0)
    }

    /// Floating "Clear All" pill, lifted above the app's tab bar.
    private var clearAllBar: some View {
        Button(role: .destructive) {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            showClearConfirm = true
        } label: {
            Label(showPrivate ? "Clear All Private Tabs" : "Clear All Tabs", systemImage: "trash")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundColor(Color(red: 0.95, green: 0.35, blue: 0.35))
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
                .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
        .padding(.bottom, totalBottomInset + 10)
    }

    /// Zoom the tapped card, fade the others, then switch tab and close the grid.
    private func open(_ tab: BrowserTab) {
        guard openingID == nil else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.78)) { openingID = tab.id }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
            viewModel.switchTo(tab.id)
            isPresented = false
        }
    }

    /// "All" + one chip per group + "New Group". Long-press a group to delete it.
    private var groupBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                groupChip(title: "All", color: nil, count: normalCount, selected: selectedGroup == nil) {
                    selectedGroup = nil
                }
                ForEach(extras.tabGroups) { group in
                    let count = viewModel.tabs.filter { !$0.isIncognito && extras.groupOfTab[$0.id] == group.id }.count
                    groupChip(title: group.name, color: group.color, count: count, selected: selectedGroup == group.id) {
                        selectedGroup = group.id
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            withAnimation(spring) {
                                if selectedGroup == group.id { selectedGroup = nil }
                                extras.deleteGroup(group.id)
                            }
                        } label: {
                            Label("Delete Group (keeps tabs)", systemImage: "trash")
                        }
                    }
                }
                Button {
                    tabForNewGroup = nil
                    newGroupName = ""
                    showNewGroup = true
                } label: {
                    Label("New Group", systemImage: "plus")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.7))
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .overlay(Capsule().stroke(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private func groupChip(title: String, color: Color?, count: Int, selected: Bool,
                           action: @escaping () -> Void) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(spring) { action() }
        } label: {
            HStack(spacing: 6) {
                if let color { Circle().fill(color).frame(width: 8, height: 8) }
                Text(title).font(.system(size: 13, weight: .semibold, design: .rounded))
                Text("\(count)").font(.system(size: 11, weight: .bold, design: .rounded)).opacity(0.6)
            }
            .foregroundColor(selected ? .black : .white)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(Capsule().fill(selected ? AnyShapeStyle(color ?? Color.white) : AnyShapeStyle(Color.white.opacity(0.08))))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(count) tabs")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: showPrivate ? "eyeglasses" : "square.on.square")
                .font(.system(size: 30, weight: .light))
                .foregroundColor(showPrivate ? Self.sky : .white.opacity(0.4))
            Text(isFiltering ? "No matching tabs" : (showPrivate ? "No private tabs" : "No tabs open"))
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(.white.opacity(0.5))
            if showPrivate {
                Text("Private tabs keep no history, cookies or cache.")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.35))
            }
        }
    }
}

// MARK: - Tab Card

private struct BrowserTabCard: View {
    let tab: BrowserTab
    let isActive: Bool
    var isOpening: Bool = false
    var othersOpening: Bool = false
    var group: TabGroup? = nil
    var groups: [TabGroup] = []
    let onSelect: () -> Void
    let onClose: () -> Void
    var onMove: (TabGroup.ID?) -> Void = { _ in }
    var onNewGroup: () -> Void = {}

    private static let cyan = Color(red: 0.36, green: 0.82, blue: 0.98)
    private static let sky = Color(red: 0.27, green: 0.55, blue: 1.0)

    private var borderGradient: LinearGradient {
        isActive
            ? LinearGradient(colors: [Self.cyan, Self.sky], startPoint: .topLeading, endPoint: .bottomTrailing)
            : LinearGradient(colors: [tab.isIncognito ? Self.sky.opacity(0.25) : Color.white.opacity(0.09)],
                             startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                thumbnail

                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundColor(.white.opacity(0.75))
                        .background(Circle().fill(Color.black.opacity(0.55)))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(2)
            }

            HStack(spacing: 5) {
                if let group {
                    Capsule().fill(group.color).frame(width: 4, height: 12)
                        .accessibilityLabel("Group \(group.name)")
                }
                faviconView
                Text(tab.displayTitle)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                if isActive {
                    Circle().fill(Self.cyan).frame(width: 5, height: 5)
                }
                if tab.isIncognito {
                    Image(systemName: "eyeglasses")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Self.sky)
                }
            }
            .padding(.horizontal, 6)
        }
        .padding(8)
        .background(tab.isIncognito ? Self.sky.opacity(0.06) : Color.white.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(borderGradient, lineWidth: isActive ? 2 : 1)
        )
        .shadow(color: isActive ? Self.cyan.opacity(0.28) : .clear, radius: 12, y: 4)
        .scaleEffect(isOpening ? 1.08 : (othersOpening ? 0.93 : 1))
        .opacity(othersOpening ? 0.35 : 1)
        .zIndex(isOpening ? 1 : 0)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .contextMenu {
            if !tab.isIncognito {
                Menu {
                    ForEach(groups) { g in
                        Button { onMove(g.id) } label: {
                            if g.id == group?.id { Label(g.name, systemImage: "checkmark") } else { Text(g.name) }
                        }
                    }
                    if group != nil {
                        Button { onMove(nil) } label: { Label("Remove from Group", systemImage: "minus.circle") }
                    }
                    Divider()
                    Button(action: onNewGroup) { Label("New Group…", systemImage: "plus") }
                } label: {
                    Label("Move to Group", systemImage: "folder")
                }
            }
            Button(role: .destructive, action: onClose) {
                Label("Close Tab", systemImage: "xmark")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(tab.displayTitle)\(isActive ? ", current tab" : "")")
        .accessibilityAction(named: "Close tab", onClose)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: isActive)
    }

    private var thumbnail: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tab.isIncognito ? Self.sky.opacity(0.10) : Color.white.opacity(0.045))

            if let snapshot = tab.snapshot {
                Color.clear
                    .overlay(alignment: .top) {
                        Image(uiImage: snapshot)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
            } else {
                Image(systemName: tab.isIncognito ? "eyeglasses" : "globe")
                    .font(.system(size: 26))
                    .foregroundColor(tab.isIncognito ? Self.sky.opacity(0.5) : .white.opacity(0.22))
            }
        }
        // Tall portrait card (about 3:4) instead of the old 100pt strip.
        .frame(maxWidth: .infinity)
        .aspectRatio(0.78, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.07), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var faviconView: some View {
        if let favicon = tab.favicon {
            Image(uiImage: favicon)
                .resizable()
                .scaledToFit()
                .frame(width: 14, height: 14)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        } else {
            Image(systemName: "globe")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.35))
        }
    }
}
