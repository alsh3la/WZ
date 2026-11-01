//
//  BookmarksView.swift
//  Menu tab → Bookmarks (temporary links). Built on MenuDesignTokens / AccentTheme.
//
//  Tap a row to open it in the Browser (a new tab); touch & hold for Open / Copy / Move to Category /
//  Rename / Refresh Preview / Delete.
//
//  v2: favicons, link-preview cards (List ⇄ Cards toggle), and categories with filter chips.
//

import SwiftUI
import UIKit

struct BookmarksView: View {
    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var store = BookmarkStore.shared
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @ObservedObject private var settings = AppSettingsStore.shared

    @AppStorage("bookmarks.layout") private var layoutRaw = "list"   // "list" | "cards"

    private enum Filter: Hashable {
        case all
        case uncategorized
        case category(String)
    }

    @State private var query = ""
    @State private var filter: Filter = .all
    @State private var showAdd = false
    @State private var addDraft = ""
    @State private var renaming: Bookmark?
    @State private var renameDraft = ""
    @State private var categorizing: Bookmark?          // "New Category…" target
    @State private var categoryDraft = ""
    @State private var renamingCategory: String?
    @State private var renameCategoryDraft = ""
    @State private var notice: String?
    @FocusState private var searchFocused: Bool

    private var accent: Color { accentManager.current.accent }
    private var isCards: Bool { layoutRaw == "cards" }

    /// Falls back to "All" if the selected category no longer exists (renamed / emptied / deleted).
    private var activeFilter: Filter {
        if case .category(let name) = filter, !store.categories.contains(name) { return .all }
        return filter
    }

    /// Category new links are filed under while a category chip is selected.
    private var currentCategory: String? {
        if case .category(let name) = activeFilter { return name }
        return nil
    }

    private var filtered: [Bookmark] {
        var items = store.bookmarks
        switch activeFilter {
        case .all: break
        case .uncategorized: items = items.filter { $0.category == nil }
        case .category(let name): items = items.filter { $0.category == name }
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return items }
        return items.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.url.absoluteString.localizedCaseInsensitiveContains(q)
                || ($0.category?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                header
                if !store.bookmarks.isEmpty { searchField }
                if !store.categories.isEmpty { categoryBar }
                if let notice { noticePill(notice) }

                if store.bookmarks.isEmpty {
                    emptyState
                } else if filtered.isEmpty {
                    Text(query.isEmpty ? "Nothing in this category yet" : "No bookmarks match “\(query)”")
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                } else if isCards {
                    LazyVStack(spacing: 14) {
                        ForEach(filtered) { bookmark in card(bookmark) }
                    }
                } else {
                    MenuGroupedSection {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { index, bookmark in
                            row(bookmark)
                            if index < filtered.count - 1 { MenuRowDivider() }
                        }
                    }
                }
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .menuScreenBackground(image: settings.backgroundImage)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !store.bookmarks.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { layoutRaw = isCards ? "list" : "cards" }
                    } label: {
                        Image(systemName: isCards ? "list.bullet" : "rectangle.grid.1x2")
                            .foregroundColor(accent)
                    }
                    .accessibilityLabel(isCards ? "Show as list" : "Show as cards")
                }
                Menu {
                    Button { addDraft = ""; showAdd = true } label: { Label("Add Link", systemImage: "plus") }
                    Button { pasteFromClipboard() } label: { Label("Paste from Clipboard", systemImage: "doc.on.clipboard") }
                    if !store.bookmarks.isEmpty {
                        Button {
                            UIPasteboard.general.string = store.exportText()
                            flash("Copied \(store.bookmarks.count) links")
                        } label: { Label("Copy All Links", systemImage: "doc.on.doc") }
                    }
                } label: {
                    Image(systemName: "plus.circle.fill").foregroundColor(accent)
                }
            }
        }
        .alert(currentCategory.map { "Add to “\($0)”" } ?? "Add Bookmark", isPresented: $showAdd) {
            TextField("Paste a link or text with links", text: $addDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Add") { report(store.addLinks(in: addDraft, category: currentCategory)); addDraft = "" }
            Button("Cancel", role: .cancel) { addDraft = "" }
        }
        .alert("Rename Bookmark", isPresented: Binding(get: { renaming != nil },
                                                       set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $renameDraft)
            Button("Save") {
                if let id = renaming?.id, !renameDraft.trimmingCharacters(in: .whitespaces).isEmpty {
                    store.rename(id, to: renameDraft.trimmingCharacters(in: .whitespaces))
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert("New Category", isPresented: Binding(get: { categorizing != nil },
                                                    set: { if !$0 { categorizing = nil } })) {
            TextField("Category name", text: $categoryDraft)
            Button("Create") {
                if let id = categorizing?.id { store.setCategory(id, to: categoryDraft) }
                categorizing = nil
            }
            Button("Cancel", role: .cancel) { categorizing = nil }
        }
        .alert("Rename Category", isPresented: Binding(get: { renamingCategory != nil },
                                                       set: { if !$0 { renamingCategory = nil } })) {
            TextField("Category name", text: $renameCategoryDraft)
            Button("Save") {
                if let old = renamingCategory {
                    store.renameCategory(old, to: renameCategoryDraft)
                    let new = renameCategoryDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !new.isEmpty, case .category(let selected) = filter, selected == old {
                        filter = .category(store.categories.first { $0.caseInsensitiveCompare(new) == .orderedSame } ?? new)
                    }
                }
                renamingCategory = nil
            }
            Button("Cancel", role: .cancel) { renamingCategory = nil }
        }
        .task {
            store.importPending()            // pick up links queued by the share extension
            store.refreshMissingPreviews()   // favicons / previews for older or failed saves
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("SAVED · LINKS")
                .font(tokens.typography.eyebrow)
                .tracking(tokens.typography.eyebrowTracking)
                .foregroundStyle(LinearGradient(colors: accentManager.current.gradient,
                                                startPoint: .leading, endPoint: .trailing))
            Text("Bookmarks")
                .font(tokens.typography.largeTitle)
                .foregroundColor(tokens.colors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(store.bookmarks.count == 1 ? "1 link" : "\(store.bookmarks.count) links")
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
                .contentTransition(.numericText())
        }
        .padding(.top, 4)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(searchFocused ? accent : tokens.colors.textSecondary)
            TextField("", text: $query, prompt: Text("Search bookmarks").foregroundColor(tokens.colors.textSecondary))
                .font(.system(size: 15))
                .foregroundColor(tokens.colors.textPrimary)
                .focused($searchFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(tokens.colors.textSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous).fill(tokens.colors.groupBackground))
        .overlay(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
            .strokeBorder(searchFocused ? accent.opacity(0.75) : tokens.colors.divider,
                          lineWidth: searchFocused ? 1 : 0.5))
    }

    private func noticePill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .foregroundColor(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(accent))
            .frame(maxWidth: .infinity)
            .transition(.scale.combined(with: .opacity))
    }

    // MARK: Categories

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All", count: store.bookmarks.count, target: .all)
                ForEach(store.categories, id: \.self) { name in
                    chip(name, count: store.count(in: name), target: .category(name))
                        .contextMenu {
                            Button {
                                renameCategoryDraft = name
                                renamingCategory = name
                            } label: { Label("Rename Category", systemImage: "pencil") }
                            Button(role: .destructive) {
                                store.deleteCategory(name)
                            } label: { Label("Delete Category", systemImage: "trash") }
                        }
                }
                if store.count(in: nil) > 0 {
                    chip("Uncategorized", count: store.count(in: nil), target: .uncategorized)
                }
            }
        }
    }

    private func chip(_ title: String, count: Int, target: Filter) -> some View {
        let selected = activeFilter == target
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) { filter = target }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                Text("\(count)").opacity(0.65)
            }
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .foregroundColor(selected ? .white : tokens.colors.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule().fill(selected ? accent : tokens.colors.groupBackground))
            .overlay(Capsule().strokeBorder(selected ? Color.clear : tokens.colors.divider, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    private func categoryTag(_ name: String) -> some View {
        Text(name)
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .foregroundColor(accent)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(accent.opacity(0.15)))
    }

    // MARK: Rows (list layout)

    private func row(_ bookmark: Bookmark) -> some View {
        Button { open(bookmark) } label: {
            HStack(spacing: 12) {
                BookmarkFavicon(bookmark: bookmark, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(bookmark.title)
                            .font(tokens.typography.title)
                            .foregroundColor(tokens.colors.textPrimary)
                            .lineLimit(1)
                        if let category = bookmark.category { categoryTag(category) }
                    }
                    Text(bookmark.url.absoluteString)
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(tokens.colors.chevron)
            }
            .padding(.vertical, tokens.spacing.rowVerticalPadding)
            .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableRowStyle())
        .contextMenu { menuItems(bookmark) }
    }

    // MARK: Cards (preview layout)

    private func card(_ bookmark: Bookmark) -> some View {
        Button { open(bookmark) } label: {
            VStack(alignment: .leading, spacing: 0) {
                BookmarkPreviewImage(bookmark: bookmark)
                    .frame(height: 160)
                    .frame(maxWidth: .infinity)
                    .clipped()

                HStack(alignment: .top, spacing: 10) {
                    BookmarkFavicon(bookmark: bookmark, size: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(bookmark.title)
                            .font(tokens.typography.title)
                            .foregroundColor(tokens.colors.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            Text(bookmark.displayHost)
                                .font(tokens.typography.subtitle)
                                .foregroundColor(tokens.colors.textSecondary)
                                .lineLimit(1)
                            if let category = bookmark.category { categoryTag(category) }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
            }
            .background(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous).fill(tokens.colors.groupBackground))
            .clipShape(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
                .strokeBorder(tokens.colors.divider, lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu { menuItems(bookmark) }
    }

    // MARK: Shared context menu

    @ViewBuilder
    private func menuItems(_ bookmark: Bookmark) -> some View {
        Button { open(bookmark) } label: { Label("Open", systemImage: "arrow.up.right.square") }
        Button {
            UIPasteboard.general.string = bookmark.url.absoluteString
            flash("Link copied")
        } label: { Label("Copy Link", systemImage: "doc.on.doc") }

        Menu {
            ForEach(store.categories, id: \.self) { name in
                Button { store.setCategory(bookmark.id, to: name) } label: {
                    if bookmark.category == name {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
            Button {
                categoryDraft = ""
                categorizing = bookmark
            } label: { Label("New Category…", systemImage: "plus") }
            if bookmark.category != nil {
                Button(role: .destructive) { store.setCategory(bookmark.id, to: nil) } label: {
                    Label("Remove from Category", systemImage: "minus.circle")
                }
            }
        } label: { Label("Move to Category", systemImage: "folder") }

        Button { renameDraft = bookmark.title; renaming = bookmark } label: { Label("Rename", systemImage: "pencil") }
        Button { store.fetchPreview(for: bookmark.id); flash("Refreshing preview…") } label: {
            Label("Refresh Preview", systemImage: "arrow.clockwise")
        }
        Button(role: .destructive) {
            withAnimation { store.remove(bookmark.id) }
        } label: { Label("Delete", systemImage: "trash") }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "bookmark")
                .font(.system(size: 30, weight: .light))
                .foregroundColor(tokens.colors.textSecondary)
            Text("No bookmarks yet")
                .font(tokens.typography.title)
                .foregroundColor(tokens.colors.textPrimary)
            Text("Share a link to Grim and choose Save Bookmark, or paste one here.")
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
                .multilineTextAlignment(.center)
            Button { pasteFromClipboard() } label: {
                Text("Paste from Clipboard")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(accent))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    // MARK: Actions

    /// Opens straight in the Browser (a new tab). Doesn't go through the share chooser,
    /// since choosing to open a saved link is already the decision.
    private func open(_ bookmark: Bookmark) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        IncomingURLRouter.shared.pendingURL = bookmark.url
    }

    private func pasteFromClipboard() {
        guard let text = UIPasteboard.general.string else { flash("Clipboard is empty"); return }
        report(store.addLinks(in: text, category: currentCategory))
    }

    private func report(_ result: BookmarkStore.AddResult) {
        switch (result.added, result.skipped) {
        case (0, 0): flash("No links found")
        case (0, _): flash("Already saved")
        case (_, 0): flash(result.added == 1 ? "Saved 1 bookmark" : "Saved \(result.added) bookmarks")
        default: flash("Saved \(result.added), skipped \(result.skipped) duplicates")
        }
    }

    private func flash(_ text: String) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { notice = text }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation { notice = nil }
        }
    }
}

// MARK: - Favicon

/// Site icon from the link preview, or an amber letter badge until/unless one is available.
private struct BookmarkFavicon: View {
    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var store = BookmarkStore.shared
    let bookmark: Bookmark
    let size: CGFloat

    @State private var image: UIImage?

    var body: some View {
        let colors = tokens.colors.accents.amber
        let radius = tokens.radii.iconBadge
        ZStack {
            if let image {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.white.opacity(0.95))
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(size * 0.14)
            } else {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(colors.background)
                Text(String(bookmark.displayHost.first ?? "•").uppercased())
                    .font(.system(size: size * 0.46, weight: .bold, design: .rounded))
                    .foregroundColor(colors.foreground)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .task(id: bookmark.iconFile) {
            guard let name = bookmark.iconFile else { image = nil; return }
            image = await store.loadImage(named: name)
        }
    }
}

// MARK: - Preview image (cards)

/// Large preview image for the card layout, with a tinted placeholder while there is none.
private struct BookmarkPreviewImage: View {
    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var store = BookmarkStore.shared
    let bookmark: Bookmark

    @State private var image: UIImage?

    var body: some View {
        let colors = tokens.colors.accents.amber
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                colors.background
                if bookmark.previewFetchedAt == nil {
                    ProgressView()
                } else {
                    Image(systemName: "globe")
                        .font(.system(size: 34, weight: .light))
                        .foregroundColor(colors.foreground.opacity(0.8))
                }
            }
        }
        .task(id: bookmark.imageFile) {
            guard let name = bookmark.imageFile else { image = nil; return }
            image = await store.loadImage(named: name)
        }
    }
}
