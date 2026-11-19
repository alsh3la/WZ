//
//  AppCleaner.swift
//  Grim
//
//  Menu ▸ Cleaner: see what the app is using and free space.
//
//   • Usage bar: Documents · Library · Caches · Temp · Trash.
//   • Junk: Caches (Library/Caches + URL / WebKit caches), Temporary Files (tmp),
//     Inbox (Documents/Inbox, files left over from "Open in…") and Library Trash.
//     Each group opens into its items, which can be deleted one by one or all together.
//     Items changed in the last 10 minutes are skipped ("In use") so running downloads
//     and open files aren't pulled out from under the app.
//   • Largest Files: the 10 biggest files anywhere in the app's container. Tap to
//     preview; Documents files go to the Library Trash, everything else is deleted.
//
//  Styled with the Menu tokens (MenuDesignTokens / MenuViewModifiers) and the Accent Theme.
//  Wired in MenuView as MenuRoute.cleaner.
//
//  Requires iOS 17+.
//

import SwiftUI
import QuickLook
import WebKit

// MARK: - Model

nonisolated enum CleanerKind: String, CaseIterable, Identifiable, Sendable {
    case caches, temp, inbox, trash
    var id: String { rawValue }

    var title: String {
        switch self {
        case .caches: return "Caches"
        case .temp:   return "Temporary Files"
        case .inbox:  return "Inbox"
        case .trash:  return "Library Trash"
        }
    }

    var detail: String {
        switch self {
        case .caches: return "Thumbnails, artwork, web and network caches"
        case .temp:   return "Leftovers from downloads, imports and exports"
        case .inbox:  return "Copies left by \"Open in…\" and share"
        case .trash:  return "Deleted Library items (kept \(LibraryTrash.retentionDays) days)"
        }
    }

    var icon: String {
        switch self {
        case .caches: return "internaldrive"
        case .temp:   return "clock.arrow.circlepath"
        case .inbox:  return "tray.and.arrow.down"
        case .trash:  return "trash"
        }
    }

    /// Part of "Clean All". Trash is permanent, so it has its own button.
    var inCleanAll: Bool { self != .trash }
}

nonisolated struct CleanerItem: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String
    let size: Int64
    let modified: Date?
    /// Changed in the last few minutes: probably in use, skipped by Clean.
    let isRecent: Bool
    var id: URL { url }
}

nonisolated struct CleanerCategory: Identifiable, Sendable {
    let kind: CleanerKind
    var items: [CleanerItem]
    var id: CleanerKind { kind }
    var size: Int64 { items.reduce(0) { $0 + $1.size } }
    var cleanableSize: Int64 { items.filter { !$0.isRecent }.reduce(0) { $0 + $1.size } }
}

nonisolated struct CleanerFile: Identifiable, Hashable, Sendable {
    let url: URL
    let size: Int64
    let modified: Date?
    /// "Documents/Movies", "Library/Caches", "tmp" …
    let location: String
    let inDocuments: Bool
    let inTrash: Bool
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

nonisolated struct CleanerReport: Sendable {
    var categories: [CleanerCategory] = []
    var largest: [CleanerFile] = []
    var documents: Int64 = 0       // without .Trash and Inbox
    var library: Int64 = 0         // without Caches
    var caches: Int64 = 0
    var temp: Int64 = 0
    var trash: Int64 = 0
    var inbox: Int64 = 0

    var total: Int64 { documents + library + caches + temp + trash + inbox }
    var junk: Int64 { categories.filter { $0.kind.inCleanAll }.reduce(0) { $0 + $1.cleanableSize } }

    func category(_ k: CleanerKind) -> CleanerCategory? { categories.first { $0.kind == k } }
}

// MARK: - Scanner (off the main thread)

nonisolated enum AppCleanerScanner {
    static let recentWindow: TimeInterval = 10 * 60
    static let largestCount = 10

    private static var fm: FileManager { .default }
    static var home: URL { URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true) }
    static var documents: URL { fm.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static var library: URL { fm.urls(for: .libraryDirectory, in: .userDomainMask)[0] }
    static var caches: URL { fm.urls(for: .cachesDirectory, in: .userDomainMask)[0] }
    static var temp: URL { fm.temporaryDirectory }
    static var inbox: URL { documents.appendingPathComponent("Inbox", isDirectory: true) }

    private static let sizeKeys: Set<URLResourceKey> = [
        .isRegularFileKey, .isDirectoryKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
        .fileSizeKey, .contentModificationDateKey
    ]

    static func scan() -> CleanerReport {
        var r = CleanerReport()
        r.categories = CleanerKind.allCases.map { CleanerCategory(kind: $0, items: items(for: $0)) }
        r.caches = r.category(.caches)?.size ?? 0
        r.temp = r.category(.temp)?.size ?? 0
        r.trash = r.category(.trash)?.size ?? 0
        r.inbox = r.category(.inbox)?.size ?? 0
        r.documents = max(0, size(of: documents) - r.trash - r.inbox)
        r.library = max(0, size(of: library) - r.caches)
        r.largest = largestFiles()
        return r
    }

    static func items(for kind: CleanerKind) -> [CleanerItem] {
        switch kind {
        case .caches: return children(of: caches)
        case .temp:   return children(of: temp)
        case .inbox:  return children(of: inbox)
        case .trash:
            return LibraryTrash.list().map {
                CleanerItem(url: $0.folder, name: $0.name, size: $0.size, modified: $0.deleted, isRecent: false)
            }
        }
    }

    private static func children(of dir: URL) -> [CleanerItem] {
        let urls = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(sizeKeys),
                                                options: [])) ?? []
        let cutoff = Date().addingTimeInterval(-recentWindow)
        return urls.map { u in
            let modified = latestModification(of: u)
            return CleanerItem(url: u, name: u.lastPathComponent, size: size(of: u),
                               modified: modified, isRecent: (modified ?? .distantPast) > cutoff)
        }
        .sorted { $0.size > $1.size }
    }

    /// Bytes on disk for a file or a whole folder.
    static func size(of url: URL) -> Int64 {
        let v = try? url.resourceValues(forKeys: sizeKeys)
        if v?.isDirectory != true { return fileSize(v) }
        guard let e = fm.enumerator(at: url, includingPropertiesForKeys: Array(sizeKeys), options: []) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in e {
            let fv = try? f.resourceValues(forKeys: sizeKeys)
            if fv?.isRegularFile == true { total += fileSize(fv) }
        }
        return total
    }

    private static func fileSize(_ v: URLResourceValues?) -> Int64 {
        Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? v?.fileSize ?? 0)
    }

    /// A folder counts as "in use" if anything inside it changed recently.
    private static func latestModification(of url: URL) -> Date? {
        let v = try? url.resourceValues(forKeys: sizeKeys)
        var latest = v?.contentModificationDate
        guard v?.isDirectory == true,
              let e = fm.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey], options: [])
        else { return latest }
        for case let f as URL in e {
            if let d = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               d > (latest ?? .distantPast) { latest = d }
        }
        return latest
    }

    /// The biggest files anywhere in Documents, Library and tmp.
    static func largestFiles() -> [CleanerFile] {
        var top: [CleanerFile] = []
        let homePath = home.resolvingSymlinksInPath().path
        let docsPath = documents.resolvingSymlinksInPath().path
        let trashPath = LibraryTrash.root.resolvingSymlinksInPath().path
        for root in [documents, library, temp] {
            guard let e = fm.enumerator(at: root, includingPropertiesForKeys: Array(sizeKeys), options: []) else { continue }
            for case let f as URL in e {
                guard let v = try? f.resourceValues(forKeys: sizeKeys), v.isRegularFile == true else { continue }
                let s = fileSize(v)
                if top.count == largestCount, let smallest = top.last, s <= smallest.size { continue }
                let full = f.resolvingSymlinksInPath().path
                let parent = (full as NSString).deletingLastPathComponent
                var location = parent.hasPrefix(homePath) ? String(parent.dropFirst(homePath.count)) : parent
                if location.hasPrefix("/") { location.removeFirst() }
                let file = CleanerFile(url: f, size: s, modified: v.contentModificationDate,
                                       location: location.isEmpty ? "App" : location,
                                       inDocuments: full.hasPrefix(docsPath + "/"),
                                       inTrash: full.hasPrefix(trashPath + "/"))
                let i = top.firstIndex { $0.size < s } ?? top.count
                top.insert(file, at: i)
                if top.count > largestCount { top.removeLast() }
            }
        }
        return top
    }

    /// Deletes items for good. Returns bytes freed and how many failed.
    static func remove(_ items: [CleanerItem]) -> (freed: Int64, failed: Int) {
        var freed: Int64 = 0, failed = 0
        for item in items {
            do { try fm.removeItem(at: item.url); freed += item.size }
            catch { failed += 1 }
        }
        return (freed, failed)
    }
}

// MARK: - View model

@MainActor
final class AppCleanerModel: ObservableObject {
    @Published private(set) var report = CleanerReport()
    @Published private(set) var scanning = false
    @Published private(set) var cleaning: CleanerKind? = nil
    @Published private(set) var cleaningAll = false
    @Published var toast: String?
    private var toastTask: Task<Void, Never>?

    func scan() async {
        scanning = true
        report = await Task.detached(priority: .userInitiated) { AppCleanerScanner.scan() }.value
        scanning = false
    }

    func clean(_ kind: CleanerKind) async {
        guard let cat = report.category(kind) else { return }
        cleaning = kind
        let result = await remove(cat.items.filter { !$0.isRecent }, kind: kind)
        cleaning = nil
        await scan()
        flash(result.freed, failed: result.failed, kept: cat.items.filter(\.isRecent).count)
    }

    func cleanAll() async {
        cleaningAll = true
        var freed: Int64 = 0, failed = 0, kept = 0
        for cat in report.categories where cat.kind.inCleanAll {
            let r = await remove(cat.items.filter { !$0.isRecent }, kind: cat.kind)
            freed += r.freed; failed += r.failed
            kept += cat.items.filter(\.isRecent).count
        }
        cleaningAll = false
        await scan()
        flash(freed, failed: failed, kept: kept)
    }

    func delete(_ item: CleanerItem, in kind: CleanerKind) async {
        let r = await remove([item], kind: kind)
        await scan()
        flash(r.freed, failed: r.failed, kept: 0)
    }

    /// Documents files go to the Library Trash (restorable); anything else is deleted.
    func delete(_ file: CleanerFile) async {
        let size = file.size
        let url = file.url
        if file.inDocuments && !file.inTrash {
            let ok = await Task.detached { (try? LibraryTrash.trash(url)) != nil }.value
            await scan()
            show(ok ? "Moved \(file.name) to Trash" : "Couldn't move \(file.name)")
        } else {
            let ok = await Task.detached { (try? FileManager.default.removeItem(at: url)) != nil }.value
            await scan()
            show(ok ? "Freed \(Self.bytes(size))" : "Couldn't delete \(file.name)")
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    /// Selection delete for Largest Files: Documents files → Library Trash, the rest deleted.
    func delete(_ files: [CleanerFile]) async {
        guard !files.isEmpty else { return }
        let result = await Task.detached(priority: .userInitiated) { () -> (trashed: Int, freed: Int64, failed: Int) in
            var trashed = 0, freed: Int64 = 0, failed = 0
            for f in files {
                if f.inDocuments && !f.inTrash {
                    if (try? LibraryTrash.trash(f.url)) != nil { trashed += 1 } else { failed += 1 }
                } else {
                    if (try? FileManager.default.removeItem(at: f.url)) != nil { freed += f.size } else { failed += 1 }
                }
            }
            return (trashed, freed, failed)
        }.value
        await scan()
        var parts: [String] = []
        if result.trashed > 0 { parts.append("\(result.trashed) moved to Trash") }
        if result.freed > 0 { parts.append("Freed \(Self.bytes(result.freed))") }
        if result.failed > 0 { parts.append("\(result.failed) failed") }
        UINotificationFeedbackGenerator().notificationOccurred(result.failed > 0 ? .warning : .success)
        show(parts.isEmpty ? "Nothing deleted" : parts.joined(separator: " · "))
    }

    private func remove(_ items: [CleanerItem], kind: CleanerKind) async -> (freed: Int64, failed: Int) {
        let r = await Task.detached(priority: .userInitiated) { AppCleanerScanner.remove(items) }.value
        if kind == .caches {
            // Keep the in-memory caches in step with the files just removed.
            URLCache.shared.removeAllCachedResponses()
            let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache,
                                      WKWebsiteDataTypeFetchCache, WKWebsiteDataTypeOfflineWebApplicationCache]
            await WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast)
        }
        return r
    }

    private func flash(_ freed: Int64, failed: Int, kept: Int) {
        var text = freed > 0 ? "Freed \(Self.bytes(freed))" : "Nothing to clean"
        if kept > 0 { text += " · \(kept) in use kept" }
        if failed > 0 { text += " · \(failed) failed" }
        UINotificationFeedbackGenerator().notificationOccurred(failed > 0 ? .warning : .success)
        show(text)
    }

    private func show(_ text: String) {
        toastTask?.cancel()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { toast = text }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { toast = nil }
        }
    }

    nonisolated static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
}

// MARK: - Screen

struct AppCleanerView: View {
    var bottomInset: CGFloat = 0

    @Environment(\.menuTokens) private var tokens
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @StateObject private var model = AppCleanerModel()

    @State private var expanded: Set<CleanerKind> = []
    @State private var confirmTrash = false
    @State private var confirmDeleteFile: CleanerFile?
    @State private var previewURL: URL?
    @State private var appeared = false
    // Largest Files selection
    @State private var selectingFiles = false
    @State private var selectedFiles: Set<URL> = []
    @State private var confirmDeleteSelected = false

    private var selectedList: [CleanerFile] { report.largest.filter { selectedFiles.contains($0.url) } }
    private var selectedSize: Int64 { selectedList.reduce(0) { $0 + $1.size } }

    private var theme: AccentTheme { accentManager.current }
    private var report: CleanerReport { model.report }
    private var busy: Bool { model.scanning || model.cleaning != nil || model.cleaningAll }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                backRow
                header
                usageCard
                cleanAllButton
                junkSection
                largestSection
                footer
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .refreshable { await model.scan() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let toast = model.toast { toastView(toast) }
                if selectingFiles { selectionBar }
                Color.clear.frame(height: bottomInset)
            }
            .animation(.spring(response: 0.38, dampingFraction: 0.86), value: selectingFiles)
        }
        .menuScreenBackground(image: nil)
        .quickLookPreview($previewURL)
        .task {
            await model.scan()
            appeared = true
        }
        .onChange(of: report.largest) { _, files in
            selectedFiles = selectedFiles.filter { u in files.contains { $0.url == u } }
        }
        .confirmationDialog(selectedDeleteTitle, isPresented: $confirmDeleteSelected, titleVisibility: .visible) {
            Button("Delete \(selectedList.count) File\(selectedList.count == 1 ? "" : "s")", role: .destructive) {
                let files = selectedList
                withAnimation(.smooth(duration: 0.25)) { selectingFiles = false; selectedFiles = [] }
                Task { await model.delete(files) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(selectedDeleteMessage)
        }
        .confirmationDialog("Empty the Library Trash?", isPresented: $confirmTrash, titleVisibility: .visible) {
            Button("Empty Trash", role: .destructive) { Task { await model.clean(.trash) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(AppCleanerModel.bytes(report.trash)) will be deleted permanently.")
        }
        .confirmationDialog(
            confirmDeleteFile.map { deleteTitle(for: $0) } ?? "",
            isPresented: Binding(get: { confirmDeleteFile != nil }, set: { if !$0 { confirmDeleteFile = nil } }),
            titleVisibility: .visible
        ) {
            if let f = confirmDeleteFile {
                Button(f.inDocuments && !f.inTrash ? "Move to Trash" : "Delete", role: .destructive) {
                    Task { await model.delete(f) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let f = confirmDeleteFile, !(f.inDocuments && !f.inTrash) {
                Text("This file is outside Documents and can't be restored.")
            }
        }
    }

    // MARK: Header

    private var backRow: some View {
        Button { dismiss() } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                Text("Menu").font(.system(size: 17))
            }
            .foregroundColor(theme.soft)
        }
        .buttonStyle(.plain)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("STORAGE")
                .font(tokens.typography.eyebrow)
                .tracking(tokens.typography.eyebrowTracking)
                .foregroundStyle(LinearGradient(colors: tokens.colors.eyebrowGradient,
                                                startPoint: .leading, endPoint: .trailing))
            Text("Cleaner")
                .font(tokens.typography.largeTitle)
                .foregroundColor(tokens.colors.textPrimary)
            Group {
                if model.scanning && report.total == 0 {
                    Text("Scanning…")
                } else {
                    Text("App uses \(AppCleanerModel.bytes(report.total)) · \(AppCleanerModel.bytes(report.junk)) can be freed")
                }
            }
            .font(tokens.typography.subtitle)
            .foregroundColor(tokens.colors.textSecondary)
            .contentTransition(.numericText())
            .animation(.smooth, value: report.total)
        }
    }

    // MARK: Usage bar

    private struct Segment: Identifiable {
        let id: String
        let title: String
        let bytes: Int64
        let color: Color
    }

    private var segments: [Segment] {
        [
            Segment(id: "docs", title: "Documents", bytes: report.documents, color: theme.accent),
            Segment(id: "lib", title: "App Data", bytes: report.library, color: tokens.colors.accents.blue.foreground),
            Segment(id: "cache", title: "Caches", bytes: report.caches, color: tokens.colors.accents.amber.foreground),
            Segment(id: "tmp", title: "Temp", bytes: report.temp + report.inbox, color: tokens.colors.accents.coral.foreground),
            Segment(id: "trash", title: "Trash", bytes: report.trash, color: tokens.colors.accents.pink.foreground)
        ]
    }

    private var usageCard: some View {
        let total = max(report.total, 1)
        return VStack(alignment: .leading, spacing: 14) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(segments) { s in
                        Capsule()
                            .fill(s.color)
                            .frame(width: max(s.bytes > 0 ? 4 : 0,
                                              (geo.size.width - 8) * CGFloat(s.bytes) / CGFloat(total)))
                    }
                    Spacer(minLength: 0)
                }
                .animation(.spring(response: 0.6, dampingFraction: 0.85), value: report.total)
            }
            .frame(height: 12)
            .background(Capsule().fill(Color.white.opacity(0.06)))
            .clipShape(Capsule())
            .redacted(reason: model.scanning && report.total == 0 ? .placeholder : [])

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                ForEach(segments) { s in
                    HStack(spacing: 8) {
                        Circle().fill(s.color).frame(width: 8, height: 8)
                        Text(s.title)
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.textSecondary)
                        Spacer(minLength: 4)
                        Text(AppCleanerModel.bytes(s.bytes))
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundColor(tokens.colors.textPrimary)
                            .contentTransition(.numericText())
                    }
                }
            }
        }
        .menuCardStyle()
        .overlay(
            RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
                .strokeBorder(tokens.colors.divider, lineWidth: 0.5)
        )
    }

    // MARK: Clean All

    private var cleanAllButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            Task { await model.cleanAll() }
        } label: {
            HStack(spacing: 10) {
                if model.cleaningAll {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "sparkles").font(.system(size: 15, weight: .bold))
                }
                Text(model.cleaningAll ? "Cleaning…" : "Clean Caches & Temp Files")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                Spacer(minLength: 4)
                Text(AppCleanerModel.bytes(report.junk))
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
            }
            .foregroundColor(.white)
            .padding(.horizontal, 16)
            .frame(height: 50)
            .background(
                RoundedRectangle(cornerRadius: tokens.radii.group, style: .continuous)
                    .fill(LinearGradient(colors: [theme.accent, theme.accent.opacity(0.7)],
                                         startPoint: .leading, endPoint: .trailing))
            )
            .shadow(color: theme.accent.opacity(0.35), radius: 12, y: 4)
        }
        .buttonStyle(CleanerScaleStyle())
        .disabled(busy || report.junk == 0)
        .opacity(busy || report.junk == 0 ? 0.55 : 1)
    }

    // MARK: Junk

    private var junkSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("Junk", symbol: "sparkles.rectangle.stack.fill")
            MenuGroupedSection {
                ForEach(Array(report.categories.enumerated()), id: \.element.id) { index, cat in
                    categoryRow(cat)
                        .staggered(appeared, index: index)
                    if expanded.contains(cat.kind) {
                        itemsList(cat)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    if index < report.categories.count - 1 { MenuRowDivider() }
                }
            }
            sectionFooter("Items changed in the last 10 minutes are kept, so running downloads and open files aren't removed.")
        }
    }

    private func categoryRow(_ cat: CleanerCategory) -> some View {
        let open = expanded.contains(cat.kind)
        let isCleaning = model.cleaning == cat.kind
        return HStack(spacing: 12) {
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                    if open { expanded.remove(cat.kind) } else { expanded.insert(cat.kind) }
                }
            } label: {
                HStack(spacing: 12) {
                    SettingsIconBadge(icon: cat.kind.icon)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(cat.kind.title)
                            .font(tokens.typography.title)
                            .foregroundColor(tokens.colors.textPrimary)
                        Text(cat.items.isEmpty
                             ? "Empty"
                             : "\(AppCleanerModel.bytes(cat.size)) · \(cat.items.count) item\(cat.items.count == 1 ? "" : "s")")
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.textSecondary)
                            .contentTransition(.numericText())
                    }
                    Spacer(minLength: 6)
                    if !cat.items.isEmpty {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(tokens.colors.chevron)
                            .rotationEffect(.degrees(open ? 0 : -90))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(cat.items.isEmpty)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                if cat.kind == .trash { confirmTrash = true } else { Task { await model.clean(cat.kind) } }
            } label: {
                Group {
                    if isCleaning { ProgressView().controlSize(.small).tint(theme.soft) }
                    else { Text(cat.kind == .trash ? "Empty" : "Clean") }
                }
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundColor(cat.kind == .trash ? tokens.colors.destructive : theme.soft)
                .frame(minWidth: 58, minHeight: 30)
                .background(Capsule().fill((cat.kind == .trash ? tokens.colors.destructive : theme.accent).opacity(0.16)))
            }
            .buttonStyle(CleanerScaleStyle())
            .disabled(busy || cat.cleanableSize == 0)
            .opacity(cat.cleanableSize == 0 ? 0.4 : 1)
        }
        .padding(.vertical, tokens.spacing.rowVerticalPadding)
        .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
    }

    private func itemsList(_ cat: CleanerCategory) -> some View {
        let shown = Array(cat.items.prefix(40))
        return VStack(spacing: 0) {
            ForEach(shown) { item in
                MenuRowDivider()
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(tokens.colors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 6) {
                            Text(AppCleanerModel.bytes(item.size))
                            if let m = item.modified {
                                Text("·")
                                Text(m.formatted(.relative(presentation: .named)))
                            }
                            if item.isRecent {
                                Text("In use")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(tokens.colors.accents.amber.foreground)
                                    .padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(Capsule().fill(tokens.colors.accents.amber.background))
                            }
                        }
                        .font(.system(size: 11))
                        .foregroundColor(tokens.colors.textSecondary)
                    }
                    Spacer(minLength: 6)
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task { await model.delete(item, in: cat.kind) }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundColor(tokens.colors.textSecondary.opacity(0.7))
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    .accessibilityLabel("Delete \(item.name)")
                }
                .padding(.leading, tokens.spacing.rowDividerInset)
                .padding(.trailing, tokens.spacing.rowHorizontalPadding)
                .padding(.vertical, 8)
            }
            if cat.items.count > shown.count {
                MenuRowDivider()
                Text("+ \(cat.items.count - shown.count) more (cleaned with the group)")
                    .font(.system(size: 11))
                    .foregroundColor(tokens.colors.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, tokens.spacing.rowDividerInset)
                    .padding(.vertical, 8)
            }
        }
        .background(Color.white.opacity(0.02))
    }

    // MARK: Largest files

    private var largestSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                sectionHeader("Largest Files", symbol: "chart.bar.fill")
                Spacer(minLength: 0)
                if !report.largest.isEmpty {
                    if selectingFiles {
                        Button(selectedFiles.count == report.largest.count ? "None" : "All") {
                            UISelectionFeedbackGenerator().selectionChanged()
                            withAnimation(.smooth(duration: 0.2)) {
                                selectedFiles = selectedFiles.count == report.largest.count
                                    ? [] : Set(report.largest.map(\.url))
                            }
                        }
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundColor(theme.soft)
                        .transition(.opacity)
                    }
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                            selectingFiles.toggle()
                            if !selectingFiles { selectedFiles = [] }
                        }
                    } label: {
                        Text(selectingFiles ? "Done" : "Select")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundColor(theme.soft)
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .background(Capsule().fill(theme.accent.opacity(0.16)))
                            .overlay(Capsule().stroke(theme.accent.opacity(0.35), lineWidth: 1))
                            .contentTransition(.interpolate)
                    }
                    .buttonStyle(CleanerScaleStyle())
                    .disabled(busy)
                }
            }
            .padding(.trailing, 4)
            if report.largest.isEmpty {
                Text(model.scanning ? "Scanning…" : "No files found")
                    .font(tokens.typography.subtitle)
                    .foregroundColor(tokens.colors.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                    .menuCardStyle()
            } else {
                MenuGroupedSection {
                    ForEach(Array(report.largest.enumerated()), id: \.element.id) { index, file in
                        largeFileRow(file, rank: index + 1)
                            .staggered(appeared, index: index + 4)
                        if index < report.largest.count - 1 { MenuRowDivider() }
                    }
                }
            }
            sectionFooter(selectingFiles
                          ? "Tap files to select them. Files in Documents go to the Library Trash; others are deleted."
                          : "Tap to preview. Touch & hold to share or delete. Files in Documents go to the Library Trash.")
        }
    }

    private func largeFileRow(_ file: CleanerFile, rank: Int) -> some View {
        let biggest = max(report.largest.first?.size ?? 1, 1)
        let fraction = CGFloat(file.size) / CGFloat(biggest)
        let isOn = selectedFiles.contains(file.url)
        return Button {
            if selectingFiles {
                UISelectionFeedbackGenerator().selectionChanged()
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    if isOn { selectedFiles.remove(file.url) } else { selectedFiles.insert(file.url) }
                }
            } else {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                previewURL = file.url
            }
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    if selectingFiles {
                        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundColor(isOn ? theme.accent : tokens.colors.textSecondary)
                            .symbolEffect(.bounce, value: isOn)
                            .transition(.scale.combined(with: .opacity))
                    } else {
                        RoundedRectangle(cornerRadius: tokens.radii.iconBadge, style: .continuous)
                            .fill(theme.accent.opacity(0.16))
                        Text("\(rank)")
                            .font(.system(size: 14, weight: .heavy, design: .rounded))
                            .foregroundColor(theme.soft)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(file.name)
                            .font(tokens.typography.title)
                            .foregroundColor(tokens.colors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 6)
                        Text(AppCleanerModel.bytes(file.size))
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundColor(tokens.colors.textPrimary)
                    }
                    Text(file.inTrash ? "In Library Trash" : file.location)
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                    GeometryReader { geo in
                        Capsule()
                            .fill(LinearGradient(colors: [theme.accent, theme.soft],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(4, geo.size.width * fraction))
                    }
                    .frame(height: 3)
                }
            }
            .padding(.vertical, tokens.spacing.rowVerticalPadding)
            .padding(.horizontal, tokens.spacing.rowHorizontalPadding)
            .background(selectingFiles && isOn ? theme.accent.opacity(0.10) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableRowStyle())
        .contextMenu {
            Button {
                withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                    selectingFiles = true
                    selectedFiles.insert(file.url)
                }
            } label: { Label("Select", systemImage: "checkmark.circle") }
            Button { previewURL = file.url } label: { Label("Quick Look", systemImage: "eye") }
            ShareLink(item: file.url)
            Divider()
            Button(role: .destructive) { confirmDeleteFile = file } label: {
                Label(file.inDocuments && !file.inTrash ? "Move to Trash" : "Delete",
                      systemImage: "trash")
            }
        }
    }

    // MARK: Selection bar

    private var selectedDeleteTitle: String {
        "Delete \(selectedList.count) file\(selectedList.count == 1 ? "" : "s") (\(AppCleanerModel.bytes(selectedSize)))?"
    }

    private var selectedDeleteMessage: String {
        let toTrash = selectedList.filter { $0.inDocuments && !$0.inTrash }.count
        let permanent = selectedList.count - toTrash
        switch (toTrash, permanent) {
        case (_, 0): return "They go to the Library Trash and can be restored for \(LibraryTrash.retentionDays) days."
        case (0, _): return "These files are outside Documents and can't be restored."
        default: return "\(toTrash) go to the Library Trash. \(permanent) outside Documents will be deleted permanently."
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(selectedFiles.isEmpty ? "Select files" : "\(selectedList.count) selected")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .contentTransition(.numericText())
                Text(AppCleanerModel.bytes(selectedSize))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundColor(tokens.colors.textSecondary)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 8)
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                confirmDeleteSelected = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "trash.fill").font(.system(size: 13, weight: .bold))
                    Text("Delete").font(.system(size: 14, weight: .bold, design: .rounded))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 16)
                .frame(height: 38)
                .background(Capsule().fill(tokens.colors.destructive))
            }
            .buttonStyle(CleanerScaleStyle())
            .disabled(selectedFiles.isEmpty || busy)
            .opacity(selectedFiles.isEmpty ? 0.45 : 1)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
        .padding(.horizontal, 16).padding(.bottom, 8)
        .animation(.smooth(duration: 0.2), value: selectedFiles)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func deleteTitle(for f: CleanerFile) -> String {
        "\(f.inDocuments && !f.inTrash ? "Move" : "Delete") \"\(f.name)\" (\(AppCleanerModel.bytes(f.size)))\(f.inDocuments && !f.inTrash ? " to Trash" : "")?"
    }

    // MARK: Pieces

    private func sectionHeader(_ title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(theme.soft)
            Text(title).menuSectionHeaderStyle()
            if model.scanning {
                ProgressView().controlSize(.mini).tint(theme.soft)
            }
        }
    }

    private func sectionFooter(_ text: String) -> some View {
        Text(text)
            .font(tokens.typography.subtitle)
            .foregroundColor(tokens.colors.textSecondary)
            .padding(.horizontal, 6)
            .padding(.top, 2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var footer: some View {
        Text("Pull down to scan again.")
            .font(tokens.typography.subtitle)
            .foregroundColor(tokens.colors.textSecondary.opacity(0.7))
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
    }

    private func toastView(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(theme.soft)
            Text(text)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
        .padding(.horizontal, 16).padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

// MARK: - Helpers

private struct CleanerScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

private extension View {
    /// Rows rise in one after another on first appearance.
    func staggered(_ shown: Bool, index: Int) -> some View {
        self
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 10)
            .animation(.spring(response: 0.5, dampingFraction: 0.86).delay(Double(index) * 0.04), value: shown)
    }
}
