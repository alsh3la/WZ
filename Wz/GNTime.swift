//
//  NewsTime.swift
//  Grim
//
//  Created by rs on 05/11/2026.
//


//
//  GameNewsView.swift
//  Gaming News screen (pushed from GameHubView) + its Sources sheet.
//  Backed by GameNewsStore only; the main RSS engine and Inbox are never touched.
//

import SwiftUI

private let newsAccent = Color(red: 1.0, green: 0.62, blue: 0.27)

private enum NewsTime {
    static let formatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()
    static func text(_ date: Date?) -> String {
        guard let date else { return "" }
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - News screen

struct GameNewsView: View {
    let bottomInset: CGFloat

    @ObservedObject private var store = GameNewsStore.shared
    @ObservedObject private var settingsStore = AppSettingsStore.shared
    @Environment(\.openURL) private var openURL

    @State private var filterID: String?          // nil = All sources
    @State private var safariItem: RSSSafariItem?
    @State private var showSources = false

    private var backgroundImage: UIImage? {
        settingsStore.showBackgroundOnGameHub ? settingsStore.backgroundImage : nil
    }

    private var shown: [GameNewsArticle] {
        let list = store.visibleArticles
        guard let filterID else { return list }
        return list.filter { $0.sourceID == filterID }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                header
                chips
                if shown.isEmpty { emptyState } else { ForEach(shown) { card($0) } }
                statusLine
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, bottomInset + 24)
        }
        .refreshable { await store.refresh() }
        .background(AppHeaderTheme.backgroundView(image: backgroundImage))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSources = true } label: {
                    Image(systemName: "slider.horizontal.3").foregroundColor(newsAccent)
                }
                .accessibilityLabel("Manage sources")
            }
        }
        .task { await store.refreshIfDue() }
        .onChange(of: store.enabledSources.map(\.id)) { _, ids in
            if let filterID, !ids.contains(filterID) { self.filterID = nil }
        }
        .sheet(isPresented: $showSources) { GameNewsSourcesSheet() }
        .sheet(item: $safariItem) { item in RSSSafariView(url: item.url).ignoresSafeArea() }
    }

    // MARK: Header + filter

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "newspaper.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.5))
                AppHeaderTheme.eyebrowText("GAME HUB · NEWS")
            }
            Text("Gaming News")
                .font(.system(size: 22, weight: .black, design: .rounded))
                .foregroundColor(.white)
            Text("\(store.enabledSources.count) sources · pull down to refresh")
                .font(.system(size: 12))
                .foregroundColor(.gray)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All", selected: filterID == nil) { filterID = nil }
                ForEach(store.enabledSources) { source in
                    chip(source.title, selected: filterID == source.id) { filterID = source.id }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.snappy(duration: 0.2)) { action() }
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(selected ? .black : .white.opacity(0.85))
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Capsule().fill(selected ? newsAccent : Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    // MARK: Cards

    private func card(_ a: GameNewsArticle) -> some View {
        Button {
            guard let url = a.link else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            safariItem = RSSSafariItem(url: url)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                thumbnail(a)
                VStack(alignment: .leading, spacing: 6) {
                    Text(a.title)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)
                    HStack(spacing: 6) {
                        FeedFaviconView(url: a.iconURL, size: 16, showsBackground: false)
                        Text(a.sourceTitle)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(newsAccent)
                            .lineLimit(1)
                        let time = NewsTime.text(a.date)
                        if !time.isEmpty {
                            Text("· \(time)")
                                .font(.system(size: 11))
                                .foregroundColor(.gray)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(LinearGradient(colors: [newsAccent.opacity(0.5), newsAccent.opacity(0)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let url = a.link {
                Button { openURL(url) } label: { Label("Open in Safari", systemImage: "safari") }
                Button { UIPasteboard.general.string = url.absoluteString } label: {
                    Label("Copy Link", systemImage: "doc.on.doc")
                }
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
            }
        }
    }

    /// Thumbnail is 16:9 (what almost every news site publishes), so headline images are no
    /// longer cropped into a square. Any image that still isn't 16:9 is shown in full
    /// (letterboxed) over a blurred copy of itself instead of being cut off.
    private static let thumbWidth: CGFloat = 140
    private static let thumbHeight: CGFloat = 79

    private func thumbnail(_ a: GameNewsArticle) -> some View {
        AsyncImage(url: a.imageURL) { phase in
            switch phase {
            case .success(let image):
                ZStack {
                    image.resizable().scaledToFill()
                        .scaleEffect(1.3)
                        .blur(radius: 14)
                        .opacity(0.55)
                    image.resizable().scaledToFit()
                }
            default:
                ZStack {
                    Color.white.opacity(0.06)
                    FeedFaviconView(url: a.iconURL, size: 34)
                }
            }
        }
        .frame(width: Self.thumbWidth, height: Self.thumbHeight)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: States

    private var emptyState: some View {
        VStack(spacing: 10) {
            if store.isRefreshing {
                ProgressView().tint(.white)
                Text("Loading headlines…")
                    .font(.system(size: 13)).foregroundColor(.gray)
            } else {
                Image(systemName: "newspaper")
                    .font(.system(size: 32, weight: .light))
                    .foregroundColor(.gray.opacity(0.6))
                Text("No headlines yet")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                Text("Pull down to refresh, or turn on a source in the sliders menu.")
                    .font(.system(size: 13)).foregroundColor(.gray)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 50)
    }

    @ViewBuilder
    private var statusLine: some View {
        if !store.failedTitles.isEmpty {
            Text("Couldn't load: " + store.failedTitles.joined(separator: ", "))
                .font(.system(size: 11)).foregroundColor(.red.opacity(0.85))
                .multilineTextAlignment(.center)
        } else if let last = store.lastRefresh, !shown.isEmpty {
            Text("Updated " + last.formatted(date: .abbreviated, time: .shortened))
                .font(.system(size: 11)).foregroundColor(.gray)
        }
    }
}

// MARK: - Sources sheet

struct GameNewsSourcesSheet: View {
    @ObservedObject private var store = GameNewsStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = ""
    @State private var isAdding = false
    @State private var errorText: String?
    @State private var sourceToRename: GameNewsSource?
    @State private var renameText = ""
    @State private var copiedID: String?

    private var inputEmpty: Bool { urlText.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("News Sources")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button("Done") { dismiss() }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(newsAccent)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)

            addRow.padding(.horizontal, 16)

            if let errorText {
                Text(errorText)
                    .font(.system(size: 12))
                    .foregroundColor(.red.opacity(0.9))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
            }

            list
            footer
        }
        .background(Color(white: 0.08).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDragIndicator(.visible)
    }

    private var addRow: some View {
        HStack(spacing: 10) {
            TextField("", text: $urlText, prompt: Text("Add a gaming feed URL").foregroundColor(.gray))
                .font(.system(size: 15))
                .foregroundColor(.white)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(add)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.08), lineWidth: 1))
                )
            Button(action: add) {
                Group {
                    if isAdding { ProgressView().tint(.black) }
                    else { Image(systemName: "plus").font(.system(size: 15, weight: .bold)) }
                }
                .foregroundColor(.black)
                .frame(width: 40, height: 40)
                .background(Circle().fill(newsAccent))
            }
            .disabled(isAdding || inputEmpty)
            .opacity(inputEmpty ? 0.5 : 1)
        }
    }

    private var list: some View {
        List {
            Section("Built-in") {
                ForEach(GameNewsSource.builtIn) { source in row(source) }
            }
            Section("Your Sources") {
                if store.customSources.isEmpty {
                    Text("Nothing added yet. Paste a feed URL above.")
                        .font(.system(size: 13)).foregroundColor(.gray)
                        .listRowBackground(Color.white.opacity(0.05))
                } else {
                    ForEach(store.customSources) { source in
                        row(source)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    withAnimation { store.removeSource(source) }
                                } label: { Label("Delete", systemImage: "trash") }
                                Button {
                                    renameText = source.title
                                    sourceToRename = source
                                } label: { Label("Rename", systemImage: "pencil") }
                                .tint(.blue)
                            }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .alert(
            "Rename Source",
            isPresented: Binding(get: { sourceToRename != nil }, set: { if !$0 { sourceToRename = nil } }),
            presenting: sourceToRename
        ) { source in
            TextField("Source name", text: $renameText)
            Button("Save") { store.renameSource(source, to: renameText) }
            Button("Cancel", role: .cancel) {}
        } message: { source in
            Text(source.url.host ?? source.url.absoluteString)
        }
    }

    private func row(_ source: GameNewsSource) -> some View {
        HStack(spacing: 10) {
            FeedFaviconView(url: source.iconURL, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(source.url.absoluteString)
                    .font(.system(size: 11))
                    .foregroundColor(.gray)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { copy(source) } label: {
                Image(systemName: copiedID == source.id ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(copiedID == source.id ? .green : .white.opacity(0.55))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Copy feed URL")
            Toggle("", isOn: Binding(get: { store.isEnabled(source) },
                                     set: { store.setEnabled(source, $0) }))
                .labelsHidden()
                .tint(newsAccent)
        }
        .padding(.vertical, 2)
        .listRowBackground(Color.white.opacity(0.05))
    }

    private var footer: some View {
        VStack(spacing: 6) {
            Button {
                Task { await store.refresh() }
            } label: {
                HStack(spacing: 8) {
                    if store.isRefreshing { ProgressView().tint(.black) }
                    Text("Refresh Now").font(.system(size: 15, weight: .semibold))
                }
                .foregroundColor(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white))
            }
            .disabled(store.isRefreshing)

            Button("Turn On All Built-in") { store.enableAllBuiltIn() }
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(newsAccent)
                .padding(.top, 2)

            Text("Separate from your main RSS feeds and Inbox.")
                .font(.system(size: 11))
                .foregroundColor(.gray)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func add() {
        let input = urlText
        guard !inputEmpty, !isAdding else { return }
        isAdding = true
        errorText = nil
        Task {
            do {
                try await store.addSource(input)
                urlText = ""
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                errorText = error.localizedDescription
            }
            isAdding = false
        }
    }

    private func copy(_ source: GameNewsSource) {
        UIPasteboard.general.string = source.url.absoluteString
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation { copiedID = source.id }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withAnimation { if copiedID == source.id { copiedID = nil } }
        }
    }
}
