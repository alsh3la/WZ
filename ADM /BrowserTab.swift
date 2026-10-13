//
//  BrowserTab.swift
//  Wz
//
//  Created by rs on 29/07/2026.
//


//
//  BrowserTabsView.swift
//  Wz
//
//  Created by rs on 29/07/2026.
//
//  Tab grid for BrowserDownloadView. The in-app browser keeps a single
//  shared WKWebView (see BrowserViewModel), so a "tab" here is just a
//  saved address/URL slot rather than its own live web view instance —
//  switching tabs reloads the shared web view with that slot's URL.
//

import SwiftUI

// MARK: - Tab Model

struct BrowserTab: Identifiable, Equatable {
    let id: UUID = UUID()
    var url: URL? = nil
    var addressText: String = "https://Google.com"

    /// What to show on the tab card — the page's host if it's loaded one,
    /// otherwise the raw address text so a fresh/blank tab isn't unlabeled.
    var displayTitle: String {
        if let host = url?.host, !host.isEmpty { return host }
        return addressText
    }
}

// MARK: - Tabs Grid

struct BrowserTabsView: View {
    @ObservedObject var viewModel: BrowserViewModel
    @Binding var isPresented: Bool

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 14)]

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if viewModel.tabs.isEmpty {
                    Text("No tabs open")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundColor(.white.opacity(0.4))
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(viewModel.tabs) { tab in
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
            .navigationTitle("\(viewModel.tabs.count) Tab\(viewModel.tabs.count == 1 ? "" : "s")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { isPresented = false }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        viewModel.newTab()
                        isPresented = false
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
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
            : LinearGradient(colors: [Color.white.opacity(0.09)], startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.045))
                    .frame(height: 100)
                    .overlay(
                        Image(systemName: "globe")
                            .font(.system(size: 26))
                            .foregroundColor(.white.opacity(0.22))
                    )

                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundColor(.white.opacity(0.65))
                        .background(Circle().fill(Color.black.opacity(0.45)))
                }
                .padding(6)
            }

            Text(tab.displayTitle)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
                .padding(.horizontal, 6)
        }
        .padding(8)
        .background(Color.white.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(borderGradient, lineWidth: isActive ? 2 : 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }
}
