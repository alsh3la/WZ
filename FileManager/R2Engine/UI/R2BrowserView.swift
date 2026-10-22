//
//  R2BrowserView.swift
//  R2Engine
//
//  Self-contained R2 browser with its OWN header — no NavigationView/NavigationStack, no
//  toolbar items — so it can sit inside a tab or sheet without stacking a second nav bar.
//

import Foundation
import SwiftUI
import UIKit

// MARK: - Theme & header

enum R2Theme {
    static let background = Color.black
    static let card = Color(red: 0.11, green: 0.11, blue: 0.12)
    static let secondary = Color.white.opacity(0.55)
}

struct R2IconLabel: View {
    let systemName: String
    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 36, height: 36)
            .background(Circle().fill(Color.white.opacity(0.10)))
    }
}

struct R2HeaderBar<Title: View, Trailing: View>: View {
    let eyebrow: String
    var onClose: (() -> Void)?
    let title: Title
    let trailing: Trailing

    init(eyebrow: String,
         onClose: (() -> Void)? = nil,
         @ViewBuilder title: () -> Title,
         @ViewBuilder trailing: () -> Trailing) {
        self.eyebrow = eyebrow
        self.onClose = onClose
        self.title = title()
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let onClose {
                Button(action: onClose) { R2IconLabel(systemName: "xmark") }
                    .accessibilityLabel("Close")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(eyebrow)
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(1.2)
                    .foregroundColor(R2Theme.secondary)
                title
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) { trailing }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }
}

extension R2HeaderBar where Trailing == EmptyView {
    init(eyebrow: String, onClose: (() -> Void)? = nil, @ViewBuilder title: () -> Title) {
        self.init(eyebrow: eyebrow, onClose: onClose, title: title, trailing: { EmptyView() })
    }
}

// MARK: - Browser view

public struct R2BrowserView: View {

    @ObservedObject var auth: R2AuthManager
    @AppStorage("r2.quota.alertsEnabled") private var alertsEnabled = true
    @StateObject private var model: R2BrowserModel
    private let bottomInset: CGFloat
    private let onClose: (() -> Void)?

    /// - bottomInset: extra bottom space for hosts whose container does NOT already
    ///   reserve it (nested NavigationStacks don't inherit a parent's safeAreaInset; this
    ///   view has no nested stack, so 0 is right inside a tab that uses `.safeAreaInset`).
    public init(auth: R2AuthManager = .shared, bottomInset: CGFloat = 0, onClose: (() -> Void)? = nil) {
        self.auth = auth
        self.bottomInset = bottomInset
        self.onClose = onClose
        _model = StateObject(wrappedValue: R2BrowserModel(auth: auth))
    }

    /// Host-owned model: lets a tab container keep the current bucket / folder / running transfer
    /// alive while the view itself is torn down and rebuilt on tab switches. The host must pass the
    /// SAME instance every time (StateObject adopts the first one it sees).
    init(auth: R2AuthManager = .shared, model: R2BrowserModel,
         bottomInset: CGFloat = 0, onClose: (() -> Void)? = nil) {
        self.auth = auth
        self.bottomInset = bottomInset
        self.onClose = onClose
        _model = StateObject(wrappedValue: model)
    }

    public var body: some View {
        ZStack {
            R2Theme.background.ignoresSafeArea()
            if auth.authRecord == nil {
                R2AuthView(auth: auth, onClose: onClose)
            } else {
                signedIn
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: auth.authRecord == nil) { _, signedOut in
            if signedOut { model.reset() }
        }
        .alert("Error",
               isPresented: Binding(get: { model.error != nil },
                                    set: { if !$0 { model.error = nil } }),
               presenting: model.error) { _ in
            Button("OK") { model.error = nil }
        } message: { error in
            Text(error.localizedDescription)
        }
        .sheet(item: $model.picker) { kind in
            switch kind {
            case .documents: R2DocumentPicker { model.handlePicked($0) }
            case .photos:    R2PhotoPicker { model.handlePicked($0) }
            }
        }
        .sheet(item: $model.shareItem, onDismiss: { model.cleanupShare() }) { item in
            R2ShareSheet(items: [item.url])
        }
        .sheet(isPresented: $model.showNewBucket) {
            R2NewBucketSheet { create, name, location in
                Task { await model.addBucket(create: create, name: name, location: location) }
            }
        }
        .confirmationDialog(
            "Delete file?",
            isPresented: Binding(get: { model.pendingDelete != nil },
                                 set: { if !$0 { model.pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: model.pendingDelete
        ) { obj in
            Button("Delete \(obj.filename)", role: .destructive) { Task { await model.delete(obj) } }
            Button("Cancel", role: .cancel) {}
        } message: { obj in
            Text("This permanently removes “\(obj.filename)” from \(model.selectedBucket ?? "the bucket"). It can't be undone.")
        }
        .confirmationDialog(
            "Delete bucket?",
            isPresented: Binding(get: { model.pendingBucketDelete != nil },
                                 set: { if !$0 { model.pendingBucketDelete = nil } }),
            titleVisibility: .visible,
            presenting: model.pendingBucketDelete
        ) { name in
            Button("Delete “\(name)” and All Its Files", role: .destructive) {
                Task { await model.deleteBucket(name) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { name in
            Text("Every object in “\(name)” is deleted first, then the bucket itself. This can't be undone.")
        }
    }

    // MARK: Signed-in layout

    /// Signed in: the buckets overview first, the file browser once a bucket is opened.
    private var signedIn: some View {
        Group {
            if model.showOverview {
                R2BucketsOverviewView(auth: auth, model: model, onClose: onClose)
            } else {
                browser
            }
        }
        .padding(.bottom, bottomInset)
        .overlay(alignment: .top) { toastView }
        .overlay(alignment: .bottom) { transferOverlay }
        // Free-plan alert (80 % / 100 %), shown once per level per month and metric.
        .alert(model.quotaAlert?.title ?? "R2 free plan",
               isPresented: Binding(get: { model.quotaAlert != nil },
                                    set: { if !$0 { model.quotaAlert = nil } }),
               presenting: model.quotaAlert) { _ in
            Button("OK") { model.quotaAlert = nil }
        } message: { alert in
            Text(alert.message)
        }
        // An upload that would cross the free 10 GB asks first.
        .confirmationDialog(
            "Over the free storage limit?",
            isPresented: Binding(get: { model.pendingUpload != nil },
                                 set: { if !$0 { model.expirePendingUpload() } }),
            titleVisibility: .visible,
            presenting: model.pendingUpload
        ) { pending in
            Button("Upload Anyway") { model.confirmPendingUpload(pending) }
            Button("Cancel", role: .cancel) { model.cancelPendingUpload(pending) }
        } message: { pending in
            Text(pending.message)
        }
        // Once per account — NOT on every appearance, or switching tabs would reset the folder.
        .task(id: auth.authRecord?.credentials.accountId) {
            await model.loadIfNeeded(account: auth.authRecord?.credentials.accountId)
        }
    }

    private var browser: some View {
        VStack(spacing: 0) {
            header
            breadcrumb
            content
        }
    }

    private var header: some View {
        R2HeaderBar(eyebrow: "CLOUDFLARE R2", onClose: onClose) {
            bucketMenu
        } trailing: {
            Button { Task { await model.refresh() } } label: { R2IconLabel(systemName: "arrow.clockwise") }
                .accessibilityLabel("Refresh")
            Menu {
                Button { model.picker = .documents } label: { Label("Upload Files…", systemImage: "doc.badge.plus") }
                Button { model.picker = .photos } label: { Label("Upload Photos & Videos…", systemImage: "photo.on.rectangle") }
            } label: { R2IconLabel(systemName: "square.and.arrow.up") }
                .disabled(model.selectedBucket == nil || model.transfer != nil)
            Menu {
                Toggle("Free-plan alerts", isOn: $alertsEnabled)
                Button(role: .destructive) { auth.signOut() } label: {
                    Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                }
            } label: { R2IconLabel(systemName: "ellipsis") }
        }
    }

    private var bucketMenu: some View {
        Menu {
            Button { model.showOverviewScreen() } label: { Label("All Buckets", systemImage: "square.grid.2x2") }
            Divider()
            ForEach(model.buckets) { b in
                Button { model.select(bucket: b.name) } label: {
                    if b.name == model.selectedBucket { Label(b.name, systemImage: "checkmark") }
                    else { Text(b.name) }
                }
            }
            if !model.buckets.isEmpty { Divider() }
            Button { model.showNewBucket = true } label: { Label("New or Existing Bucket…", systemImage: "plus") }
            if let sel = model.selectedBucket {
                Button(role: .destructive) { model.pendingBucketDelete = sel } label: {
                    Label("Delete “\(sel)”…", systemImage: "trash")
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(model.selectedBucket ?? "Select bucket")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .bold))
            }
            .foregroundColor(.white)
        }
    }

    @ViewBuilder private var breadcrumb: some View {
        if let bucket = model.selectedBucket, !model.pathPrefix.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    Button { model.go(to: "") } label: { Text(bucket).fontWeight(.medium) }
                    ForEach(model.pathSegments, id: \.path) { seg in
                        Text("/").foregroundColor(R2Theme.secondary)
                        Button { model.go(to: seg.path) } label: { Text(seg.name) }
                    }
                }
                .font(.footnote)
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
            }
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if model.selectedBucket == nil {
            placeholder(symbol: "tray",
                        text: model.bucketsNote ?? (model.buckets.isEmpty ? "No buckets yet" : "Select a bucket to start browsing"),
                        action: ("New or Existing Bucket…", { model.showNewBucket = true }))
        } else if model.isLoading && model.objects.isEmpty && model.commonPrefixes.isEmpty {
            ProgressView("Loading…").tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.objects.isEmpty && model.commonPrefixes.isEmpty {
            placeholder(symbol: "folder", text: model.pathPrefix.isEmpty ? "Empty bucket" : "Empty folder", action: nil)
        } else {
            List {
                if !model.commonPrefixes.isEmpty {
                    Section("Folders") {
                        ForEach(model.commonPrefixes, id: \.self) { folderRow($0) }
                    }
                    .listRowBackground(R2Theme.card)
                }
                if !model.objects.isEmpty {
                    Section("Files") {
                        ForEach(model.objects) { objectRow($0) }
                    }
                    .listRowBackground(R2Theme.card)
                }
                if model.hasMore {
                    Button { Task { await model.loadMore() } } label: {
                        HStack { Spacer(); Text(model.isLoading ? "Loading…" : "Load more"); Spacer() }
                    }
                    .disabled(model.isLoading)
                    .listRowBackground(R2Theme.card)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .refreshable { await model.refresh() }
        }
    }

    private func placeholder(symbol: String, text: String, action: (String, () -> Void)?) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 48)).foregroundColor(R2Theme.secondary)
            Text(text).font(.subheadline).foregroundColor(R2Theme.secondary).multilineTextAlignment(.center)
            if let action {
                Button(action.0, action: action.1).buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func folderRow(_ prefix: String) -> some View {
        let name = prefix.split(separator: "/").last.map(String.init) ?? prefix
        return Button { model.go(to: prefix) } label: {
            HStack {
                Image(systemName: "folder.fill").foregroundStyle(.tint)
                Text(name).foregroundColor(.white)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundColor(R2Theme.secondary)
            }
        }
    }

    private func objectRow(_ obj: R2Object) -> some View {
        HStack(spacing: 12) {
            Image(systemName: Self.symbol(for: obj.fileExtension))
                .frame(width: 24)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(obj.filename).font(.body).lineLimit(1).foregroundColor(.white)
                Text("\(obj.sizeFormatted) · \(R2DateFormatter.displayFormatter.string(from: obj.lastModified))")
                    .font(.caption)
                    .foregroundColor(R2Theme.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Menu {
                Button { model.download(obj) } label: { Label("Download", systemImage: "square.and.arrow.down") }
                Menu {
                    Button("Expires in 1 hour") { model.copyLink(obj, ttl: 3600) }
                    Button("Expires in 1 day") { model.copyLink(obj, ttl: 86_400) }
                    Button("Expires in 7 days") { model.copyLink(obj, ttl: 604_800) }
                } label: { Label("Copy Link", systemImage: "link") }
                Divider()
                Button(role: .destructive) { model.pendingDelete = obj } label: { Label("Delete…", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 20)).foregroundColor(R2Theme.secondary)
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { model.pendingDelete = obj } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private static func symbol(for ext: String?) -> String {
        switch ext ?? "" {
        case "jpg", "jpeg", "png", "heic", "gif", "webp": return "photo"
        case "mp4", "mov", "m4v", "mkv", "avi":           return "film"
        case "mp3", "m4a", "wav", "flac", "aac":          return "music.note"
        case "pdf", "doc", "docx", "txt", "md", "rtf":    return "doc.text"
        case "zip", "rar", "7z", "gz", "tar":             return "doc.zipper"
        default:                                           return "doc"
        }
    }

    // MARK: Overlays

    @ViewBuilder private var toastView: some View {
        if let toast = model.toast {
            Text(toast)
                .font(.footnote.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Capsule().fill(Color(white: 0.2)).shadow(radius: 8))
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    @ViewBuilder private var transferOverlay: some View {
        if let t = model.transfer {
            R2UploadProgressView(progress: t.fraction, message: t.title, onCancel: { model.cancelTransfer() })
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

// MARK: - New / existing bucket sheet

struct R2NewBucketSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var create = true
    @State private var name = ""
    @State private var location = ""
    /// (create?, name, locationHint?)
    let onSubmit: (Bool, String, String?) -> Void

    var body: some View {
        VStack(spacing: 0) {
            R2HeaderBar(eyebrow: "CLOUDFLARE R2", onClose: { dismiss() }) {
                Text(create ? "New bucket" : "Open bucket")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
            }
            Form {
                Section {
                    Picker("Action", selection: $create) {
                        Text("Create").tag(true)
                        Text("Open existing").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                }
                Section {
                    TextField("my-bucket", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if create {
                        Picker("Location", selection: $location) {
                            Text("Automatic").tag("")
                            ForEach(["WNAM", "ENAM", "WEUR", "EEUR", "APAC", "OC"], id: \.self) { Text($0).tag($0) }
                        }
                    }
                } header: {
                    Text("Bucket name")
                } footer: {
                    Text(create
                         ? "Creating a bucket needs an API token (not just access keys)."
                         : "Use this when your keys are limited to one bucket and can't list all buckets.")
                }
                .listRowBackground(R2Theme.card)
                Section {
                    Button {
                        onSubmit(create, name.r2Trimmed, location.isEmpty ? nil : location)
                        dismiss()
                    } label: {
                        HStack { Spacer(); Text(create ? "Create Bucket" : "Open Bucket").fontWeight(.semibold); Spacer() }
                    }
                    .disabled(name.r2Trimmed.isEmpty)
                }
                .listRowBackground(R2Theme.card)
            }
            .scrollContentBackground(.hidden)
        }
        .background(R2Theme.background.ignoresSafeArea())
        .presentationDetents([.medium, .large])
    }
}

// MARK: - View model

enum R2PickerKind: String, Identifiable {
    case documents, photos
    var id: String { rawValue }
}

struct R2ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct R2QuotaAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

struct R2PendingUpload: Identifiable {
    let id = UUID()
    let files: [R2PickedFile]
    let message: String
}

struct R2TransferState: Equatable {
    var title: String
    var fraction: Double
}

@MainActor
final class R2BrowserModel: ObservableObject {

    @Published var buckets: [R2Bucket] = []
    @Published var bucketsNote: String?
    @Published var selectedBucket: String?
    @Published var objects: [R2Object] = []
    @Published var commonPrefixes: [String] = []
    @Published var pathPrefix: String = ""
    @Published var isLoading = false
    @Published var hasMore = false
    @Published var error: R2Error?
    @Published var toast: String?
    @Published var transfer: R2TransferState?
    @Published var picker: R2PickerKind?
    @Published var shareItem: R2ShareItem?
    @Published var pendingDelete: R2Object?
    @Published var pendingBucketDelete: String?
    @Published var showNewBucket = false
    @Published var showOverview = true                 // buckets overview vs. file browser
    @Published var bucketsLoaded = false               // false until the first bucket listing finishes
    @Published var stats: [String: R2BucketStats] = [:]
    @Published var statsLoading: Set<String> = []
    @Published var quota: R2Quota?
    @Published var quotaAlert: R2QuotaAlert?
    @Published var pendingUpload: R2PendingUpload?

    let auth: R2AuthManager

    private var nextToken: String?
    private var listGeneration = 0           // bumps on every list start → stale responses are dropped
    private var transferTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var shareDir: URL?
    private var loadedAccount: String?                 // reload only once per account
    private var statsGeneration = 0
    private var opsFetchedAt: Date?
    private var cachedOps: (a: Int64, b: Int64)?

    init(auth: R2AuthManager) { self.auth = auth }

    var pathSegments: [(name: String, path: String)] {
        var running = ""
        return pathPrefix.split(separator: "/").map { part in
            running += part + "/"
            return (name: String(part), path: running)
        }
    }

    // MARK: Lifecycle

    func reset() {
        listGeneration += 1
        transferTask?.cancel(); transferTask = nil
        toastTask?.cancel()
        buckets = []; bucketsNote = nil; selectedBucket = nil
        objects = []; commonPrefixes = []; pathPrefix = ""
        isLoading = false; hasMore = false; nextToken = nil
        transfer = nil; toast = nil; error = nil
        pendingDelete = nil; pendingBucketDelete = nil
        showOverview = true; bucketsLoaded = false
        statsGeneration += 1; stats = [:]; statsLoading = []
        quota = nil; quotaAlert = nil; opsFetchedAt = nil; cachedOps = nil
        pendingUpload?.files.forEach { $0.discard() }; pendingUpload = nil
        loadedAccount = nil
        cleanupShare()
    }

    /// Runs the first load for an account; later appearances (tab switches) keep the state.
    func loadIfNeeded(account: String?) async {
        guard let account, loadedAccount != account else { return }
        loadedAccount = account
        await reload()
    }

    func reload() async {
        await refreshBuckets()
        if let sel = selectedBucket, !(buckets.isEmpty || buckets.contains(where: { $0.name == sel })) {
            selectedBucket = nil
        }
        pathPrefix = ""
        if showOverview { await loadStats(force: true) } else { await refresh() }
    }

    func refreshBuckets() async {
        defer { bucketsLoaded = true }
        do {
            let api = try R2BucketAPI(credentials: auth.requireCredentials())
            let list = try await api.listBuckets().sorted { $0.name < $1.name }
            // Keep buckets the user opened by name that the listing doesn't know about.
            let manual = buckets.filter { b in !list.contains(where: { $0.name == b.name }) && b.name == selectedBucket }
            buckets = list + manual
            bucketsNote = nil
        } catch {
            let e = R2Error.from(error)
            if e == .cancelled { return }
            // Soft failure: bucket-scoped keys can't list buckets but can still browse one.
            bucketsNote = "Couldn't list buckets (\(e.localizedDescription)). Use “New or Existing Bucket…” to open one by name."
        }
    }

    // MARK: Overview

    /// Opens a bucket from an overview card.
    func open(bucket: String) {
        showOverview = false
        select(bucket: bucket)
    }

    func showOverviewScreen() {
        showOverview = true
        Task { await loadStats() }
    }

    func refreshOverview() async {
        await refreshBuckets()
        let names = Set(buckets.map { $0.name })
        stats = stats.filter { names.contains($0.key) }
        await loadStats(force: true)
    }

    /// Size + object count per bucket, 4 at a time. Only the newest call may publish.
    func loadStats(force: Bool = false) async {
        let todo = buckets.filter { force || stats[$0.name] == nil }
        guard !todo.isEmpty else { return }
        let credentials: R2Credentials
        do { credentials = try auth.requireCredentials() } catch { present(error); return }

        statsGeneration += 1
        let gen = statsGeneration
        statsLoading = Set(todo.map { $0.name })

        var index = 0
        while index < todo.count {
            let chunk = Array(todo[index..<min(index + 4, todo.count)])
            index += 4
            await withTaskGroup(of: (String, R2BucketStats?).self) { group in
                for bucket in chunk {
                    let name = bucket.name
                    group.addTask {
                        let result = await R2BucketStatsLoader.load(bucket: name, credentials: credentials)
                        return (name, result)
                    }
                }
                for await (name, result) in group {
                    guard gen == statsGeneration else { continue }
                    statsLoading.remove(name)
                    if let result { stats[name] = result }
                }
            }
            if gen != statsGeneration { return }
        }
        if gen == statsGeneration {
            statsLoading = []
            await updateQuota()
        }
    }

    // MARK: Free-plan quota

    var alertsEnabled: Bool {
        UserDefaults.standard.object(forKey: "r2.quota.alertsEnabled") as? Bool ?? true
    }

    /// Recomputes usage from the loaded bucket stats (+ monthly operations, cached 15 min).
    func updateQuota(forceOps: Bool = false) async {
        guard !buckets.isEmpty else { return }
        var total: Int64 = 0
        var complete = true
        for bucket in buckets {
            if let s = stats[bucket.name] {
                total += s.totalBytes
                if s.isPartial { complete = false }
            } else {
                complete = false
            }
        }
        if let credentials = try? auth.requireCredentials(), credentials.supportsBucketManagement {
            let stale = opsFetchedAt.map { Date().timeIntervalSince($0) > 900 } ?? true
            if forceOps || stale {
                opsFetchedAt = Date()          // set first: a failure must not retry on every call
                if let ops = await R2QuotaLoader.monthlyOperations(credentials: credentials) {
                    cachedOps = (ops.classA, ops.classB)
                }
            }
        }
        quota = R2Quota(storageBytes: total, storageIsLowerBound: !complete,
                        classA: cachedOps?.a, classB: cachedOps?.b)
        evaluateQuotaAlerts()
    }

    /// Our own uploads / deletes move the numbers immediately (analytics lags).
    private func bumpQuota(storage delta: Int64, classA: Int64 = 0) {
        guard var q = quota else { return }
        q.storageBytes = max(0, q.storageBytes + delta)
        if let a = q.classA { q.classA = a + classA }
        quota = q
        evaluateQuotaAlerts()
    }

    /// One alert per metric per level per month (80 % → 100 %), persisted so it never nags.
    private func evaluateQuotaAlerts() {
        guard alertsEnabled, let q = quota,
              let account = auth.authRecord?.credentials.accountId else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMM"
        let period = formatter.string(from: Date())

        var lines: [String] = []
        var worst = R2Quota.Level.ok
        for metric in R2Quota.Metric.allCases {
            let level = q.level(metric)
            guard level != .ok else { continue }
            let key = "r2.quota.\(account).\(period).\(metric.rawValue)"
            guard level.rawValue > UserDefaults.standard.integer(forKey: key) else { continue }
            UserDefaults.standard.set(level.rawValue, forKey: key)
            lines.append(q.alertLine(metric))
            if level > worst { worst = level }
        }
        guard !lines.isEmpty else { return }
        let title = worst == .exceeded ? "R2 free plan exceeded" : "Approaching R2 free plan limit"
        quotaAlert = R2QuotaAlert(title: title, message: lines.joined(separator: "\n\n"))
    }

    private func storageWarning(for files: [R2PickedFile]) -> String? {
        guard alertsEnabled, let q = quota else { return nil }
        var incoming: Int64 = 0
        for file in files { incoming += file.size }
        let limit = R2Quota.freeStorageBytes
        guard q.storageBytes < limit, q.storageBytes + incoming > limit else { return nil }
        let used = ByteCountFormatter.string(fromByteCount: q.storageBytes, countStyle: .file)
        let adding = ByteCountFormatter.string(fromByteCount: incoming, countStyle: .file)
        return "You've used \(used) of the free 10 GB. This upload adds \(adding) and goes past the limit; extra storage is billed at $0.015 per GB-month."
    }

    private func startUpload(_ files: [R2PickedFile]) {
        transferTask = Task { [weak self] in
            await self?.upload(files)
            self?.transferTask = nil
        }
    }

    func confirmPendingUpload(_ pending: R2PendingUpload) {
        pendingUpload = nil
        guard selectedBucket != nil, transferTask == nil else {
            pending.files.forEach { $0.discard() }
            showToast("Another transfer is still running")
            return
        }
        startUpload(pending.files)
    }

    func cancelPendingUpload(_ pending: R2PendingUpload) {
        pendingUpload = nil
        pending.files.forEach { $0.discard() }
    }

    /// Dialog dismissed without a button (tap outside). Waits a beat so a button action that
    /// runs right after the dismissal still finds its files.
    func expirePendingUpload() {
        guard let pending = pendingUpload else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, self.pendingUpload?.id == pending.id else { return }
            self.cancelPendingUpload(pending)
        }
    }

    // MARK: Navigation

    func select(bucket: String) {
        guard bucket != selectedBucket else { return }
        selectedBucket = bucket
        go(to: "")
    }

    func go(to prefix: String) {
        pathPrefix = prefix
        objects = []; commonPrefixes = []; hasMore = false
        Task { await refresh() }
    }

    // MARK: Listing (de-duplicated: only the newest request may publish results)

    func refresh() async {
        guard let bucket = selectedBucket else { return }
        listGeneration += 1
        let gen = listGeneration
        isLoading = true
        nextToken = nil
        do {
            let engine = R2Engine(credentials: try auth.requireCredentials())
            let r = try await engine.listObjects(bucket: bucket,
                                                 prefix: pathPrefix.isEmpty ? nil : pathPrefix,
                                                 delimiter: "/")
            guard gen == listGeneration else { return }
            objects = r.objects.filter { !$0.isFolder }
            commonPrefixes = r.commonPrefixes
            hasMore = r.isTruncated
            nextToken = r.nextContinuationToken
        } catch {
            guard gen == listGeneration else { return }
            objects = []; commonPrefixes = []; hasMore = false
            present(error)
        }
        isLoading = false
    }

    func loadMore() async {
        guard let bucket = selectedBucket, let token = nextToken, !isLoading else { return }
        let gen = listGeneration
        isLoading = true
        do {
            let engine = R2Engine(credentials: try auth.requireCredentials())
            let r = try await engine.listObjects(bucket: bucket,
                                                 prefix: pathPrefix.isEmpty ? nil : pathPrefix,
                                                 delimiter: "/",
                                                 continuationToken: token)
            guard gen == listGeneration else { return }
            objects += r.objects.filter { !$0.isFolder }
            commonPrefixes += r.commonPrefixes.filter { !commonPrefixes.contains($0) }
            hasMore = r.isTruncated
            nextToken = r.nextContinuationToken
        } catch {
            guard gen == listGeneration else { return }
            present(error)
        }
        isLoading = false
    }

    // MARK: Buckets

    func addBucket(create: Bool, name: String, location: String?) async {
        do {
            if create {
                let api = try R2BucketAPI(credentials: auth.requireCredentials())
                let b = try await api.createBucket(name: name, locationHint: location)
                buckets = (buckets + [b]).sorted { $0.name < $1.name }
                showToast("Created “\(b.name)”")
                showOverview = false
                select(bucket: b.name)
            } else {
                if !buckets.contains(where: { $0.name == name }) {
                    buckets = (buckets + [R2Bucket(name: name)]).sorted { $0.name < $1.name }
                }
                showOverview = false
                select(bucket: name)
                if selectedBucket == name { await refresh() }
            }
        } catch { present(error) }
    }

    func deleteBucket(_ name: String) async {
        pendingBucketDelete = nil
        transfer = R2TransferState(title: "Deleting “\(name)”…", fraction: 0)
        defer { transfer = nil }
        do {
            let api = try R2BucketAPI(credentials: auth.requireCredentials())
            try await api.deleteBucket(name: name, force: true)
            buckets.removeAll { $0.name == name }
            stats[name] = nil
            if selectedBucket == name {
                selectedBucket = nil
                objects = []; commonPrefixes = []; pathPrefix = ""; hasMore = false
            }
            showOverview = true
            showToast("Deleted “\(name)”")
        } catch { present(error) }
    }

    // MARK: Objects

    func delete(_ obj: R2Object) async {
        pendingDelete = nil
        guard let bucket = selectedBucket else { return }
        do {
            let engine = R2Engine(credentials: try auth.requireCredentials())
            try await engine.deleteObject(bucket: bucket, key: obj.key)
            objects.removeAll { $0.key == obj.key }
            stats[bucket] = nil          // overview recounts next time
            bumpQuota(storage: -obj.size)
            showToast("Deleted \(obj.filename)")
        } catch { present(error) }
    }

    /// Copies a presigned link as plain TEXT (the old code set `pasteboard.url`, which many
    /// apps can't paste) and confirms with a toast.
    func copyLink(_ obj: R2Object, ttl: TimeInterval) {
        guard let bucket = selectedBucket else { return }
        do {
            let engine = R2Engine(credentials: try auth.requireCredentials())
            let url = try engine.presignedURL(bucket: bucket, key: obj.key, method: "GET", ttl: ttl)
            UIPasteboard.general.string = url.absoluteString
            let label = ttl >= 86_400 ? "\(Int(ttl / 86_400)) day\(ttl >= 172_800 ? "s" : "")" : "1 hour"
            showToast("Link copied · expires in \(label)")
        } catch { present(error) }
    }

    // MARK: Upload

    func handlePicked(_ result: Result<[R2PickedFile], R2Error>) {
        picker = nil
        switch result {
        case .failure(let e):
            present(e)
        case .success(let files):
            guard !files.isEmpty else { return }
            guard selectedBucket != nil, transferTask == nil else {
                files.forEach { $0.discard() }
                if transferTask != nil { showToast("Another transfer is still running") }
                return
            }
            if let message = storageWarning(for: files) {
                pendingUpload = R2PendingUpload(files: files, message: message)
                return
            }
            startUpload(files)
        }
    }

    private func upload(_ files: [R2PickedFile]) async {
        defer { files.forEach { $0.discard() } }
        guard let bucket = selectedBucket else { return }
        let engine: R2Engine
        do { engine = R2Engine(credentials: try auth.requireCredentials()) }
        catch { present(error); return }

        let prefix = pathPrefix
        var taken = Set(objects.map { $0.filename })     // never silently overwrite what's listed
        var uploaded = 0
        var uploadedBytes: Int64 = 0
        for (i, file) in files.enumerated() {
            if Task.isCancelled { break }
            let name = Self.uniqueName(file.name, taken: &taken)
            transfer = R2TransferState(title: files.count > 1 ? "Uploading \(i + 1) of \(files.count)…" : "Uploading…",
                                       fraction: 0)
            do {
                try await engine.putObject(bucket: bucket, key: prefix + name, fileURL: file.fileURL,
                                           contentType: file.contentType) { [weak self] p in
                    Task { @MainActor in self?.transfer?.fraction = p.fractionCompleted }
                }
                uploaded += 1
                uploadedBytes += file.size
            } catch {
                present(error)
                break
            }
        }
        transfer = nil
        if uploaded > 0 {
            stats[bucket] = nil          // overview recounts next time
            bumpQuota(storage: uploadedBytes, classA: Int64(uploaded))
            showToast(uploaded == 1 ? "Uploaded 1 file" : "Uploaded \(uploaded) files")
            if selectedBucket == bucket, pathPrefix == prefix { await refresh() }
        }
    }

    /// "photo.jpg" → "photo (1).jpg" when the name is already taken.
    private static func uniqueName(_ name: String, taken: inout Set<String>) -> String {
        if !taken.contains(name) { taken.insert(name); return name }
        let ns = name as NSString
        let ext = ns.pathExtension
        let base = ns.deletingPathExtension
        var n = 1
        while true {
            let candidate = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
            if !taken.contains(candidate) { taken.insert(candidate); return candidate }
            n += 1
        }
    }

    // MARK: Download

    func download(_ obj: R2Object) {
        guard let bucket = selectedBucket else { return }
        guard transferTask == nil else { showToast("Another transfer is still running"); return }
        transferTask = Task { [weak self] in
            await self?.performDownload(bucket: bucket, obj: obj)
            self?.transferTask = nil
        }
    }

    private func performDownload(bucket: String, obj: R2Object) async {
        // Unique folder per download: two files with the same name can't collide, and the whole
        // folder is removed when the share sheet closes.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("r2share-\(UUID().uuidString)")
        let dest = dir.appendingPathComponent(obj.filename)
        transfer = R2TransferState(title: "Downloading…", fraction: 0)
        defer { transfer = nil }
        do {
            let engine = R2Engine(credentials: try auth.requireCredentials())
            _ = try await engine.downloadObject(bucket: bucket, key: obj.key, to: dest) { [weak self] p in
                Task { @MainActor in self?.transfer?.fraction = p.fractionCompleted }
            }
            shareDir = dir
            shareItem = R2ShareItem(url: dest)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            present(error)
        }
    }

    func cleanupShare() {
        if let dir = shareDir { try? FileManager.default.removeItem(at: dir) }
        shareDir = nil
    }

    func cancelTransfer() { transferTask?.cancel() }

    // MARK: Messaging

    private func present(_ error: Error) {
        let e = R2Error.from(error)
        if e != .cancelled { self.error = e }
    }

    private func showToast(_ text: String) {
        toastTask?.cancel()
        withAnimation { toast = text }
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_300_000_000)
            guard !Task.isCancelled else { return }
            withAnimation { self?.toast = nil }
        }
    }
}
