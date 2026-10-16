//
//  BrowserTab 2.swift
//  Grim
//
//  Created by rs on 15/10/2026.
//


//
//  BrowserTab.swift
//  Wz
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
    let id: UUID = UUID()
    var url: URL? = nil
    var addressText: String = "https://Google.com"
    /// Private tab: no history, no persisted cookies/cache, cookies never
    /// copied to the shared download cookie jar.
    var isIncognito: Bool = false
    /// Small in-memory thumbnail of the last rendered page. Never written to disk.
    var snapshot: UIImage? = nil
    /// Small in-memory site icon. Never written to disk.
    var favicon: UIImage? = nil

    /// What to show on the tab card — the page's host if it's loaded one,
    /// otherwise the raw address text so a fresh/blank tab isn't unlabeled.
    var displayTitle: String {
        if let host = url?.host, !host.isEmpty { return host }
        return addressText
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
    /// Which group the grid is showing (normal vs private).
    @State private var showPrivate: Bool

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 14)]
    private static let violet = Color(red: 0.62, green: 0.5, blue: 0.98)

    init(viewModel: BrowserViewModel, isPresented: Binding<Bool>) {
        self._viewModel = ObservedObject(wrappedValue: viewModel)
        self._isPresented = isPresented
        self._showPrivate = State(initialValue: viewModel.activeTabIsIncognito)
    }

    private var visibleTabs: [BrowserTab] {
        viewModel.tabs.filter { $0.isIncognito == showPrivate }
    }
    private var normalCount: Int { viewModel.tabs.filter { !$0.isIncognito }.count }
    private var privateCount: Int { viewModel.tabs.filter { $0.isIncognito }.count }

    var body: some View {
        NavigationStack {
            ZStack {
                (showPrivate ? Color(red: 0.07, green: 0.05, blue: 0.12) : Color.black)
                    .ignoresSafeArea()

                if visibleTabs.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(visibleTabs) { tab in
                                BrowserTabCard(
                                    tab: tab,
                                    isActive: tab.id == viewModel.activeTabID,
                                    onSelect: {
                                        viewModel.switchTo(tab.id)
                                        isPresented = false
                                    },
                                    onClose: {
                                        viewModel.closeTab(tab.id)
                                    }
                                )
                            }
                        }
                        .padding(16)
                    }
                }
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
                        viewModel.newTab(incognito: showPrivate)
                        isPresented = false
                    } label: {
                        Image(systemName: "plus")
                    }
                }
                if showPrivate && privateCount > 0 {
                    ToolbarItem(placement: .bottomBar) {
                        Button("Close All Private Tabs", role: .destructive) {
                            withAnimation { viewModel.closeAllIncognitoTabs() }
                        }
                    }
                }
            }
            .onAppear { viewModel.captureActiveSnapshot() }
        }
        .preferredColorScheme(.dark)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: showPrivate ? "eyeglasses" : "square.on.square")
                .font(.system(size: 30, weight: .light))
                .foregroundColor(showPrivate ? Self.violet : .white.opacity(0.4))
            Text(showPrivate ? "No private tabs" : "No tabs open")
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
    let onSelect: () -> Void
    let onClose: () -> Void

    private static let cyan = Color(red: 0.36, green: 0.82, blue: 0.98)
    private static let violet = Color(red: 0.62, green: 0.5, blue: 0.98)

    private var borderGradient: LinearGradient {
        isActive
            ? LinearGradient(colors: [Self.cyan, Self.violet], startPoint: .topLeading, endPoint: .bottomTrailing)
            : LinearGradient(colors: [tab.isIncognito ? Self.violet.opacity(0.25) : Color.white.opacity(0.09)],
                             startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                thumbnail

                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundColor(.white.opacity(0.65))
                        .background(Circle().fill(Color.black.opacity(0.45)))
                }
                .padding(6)
            }

            HStack(spacing: 5) {
                faviconView
                Text(tab.displayTitle)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                if tab.isIncognito {
                    Image(systemName: "eyeglasses")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Self.violet)
                }
            }
            .padding(.horizontal, 6)
        }
        .padding(8)
        .background(tab.isIncognito ? Self.violet.opacity(0.06) : Color.white.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(borderGradient, lineWidth: isActive ? 2 : 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }

    private var thumbnail: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tab.isIncognito ? Self.violet.opacity(0.10) : Color.white.opacity(0.045))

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
                    .foregroundColor(tab.isIncognito ? Self.violet.opacity(0.5) : .white.opacity(0.22))
            }
        }
        .frame(height: 100)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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
