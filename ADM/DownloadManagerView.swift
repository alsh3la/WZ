//
//  DownloadManagerView.swift
//  Download Manager — "Pro Utility" Edition, v2

import SwiftUI
import UIKit
import Charts

// MARK: - Design System

enum Design {
    static let backgroundTop = Color(red: 0.05, green: 0.055, blue: 0.075)
    static let backgroundBottom = Color.black

    static let cyan = Color(red: 0.36, green: 0.82, blue: 0.98)
    static let sky = Color(red: 0.27, green: 0.55, blue: 1.0)

    static var signatureGradient: LinearGradient {
        LinearGradient(colors: [cyan, sky], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static let cardStroke = Color.white.opacity(0.09)
    static let cardFill = Color.white.opacity(0.045)
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.5)
    static let textTertiary = Color.white.opacity(0.32)

    static let radiusS: CGFloat = 12
    static let radiusM: CGFloat = 18
    static let radiusL: CGFloat = 26

    static func display(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    static func mono(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

// MARK: - Formatting Helpers

enum Format {
    static func size(_ bytes: Double) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: Int64(bytes))
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        let base: String = size(bytesPerSecond)
        return base + "/s"
    }

    static func eta(_ seconds: Double?) -> String {
        guard let seconds = seconds, seconds.isFinite, seconds >= 0 else { return "—:—" }
        let totalSeconds: Int = Int(seconds)
        let minutes: Int = totalSeconds / 60
        let secs: Int = totalSeconds % 60
        return String(format: "%d:%02d", minutes, secs)
    }

    static func percent(_ progress: Double) -> String {
        let clamped: Double = min(max(progress, 0), 1)
        let value: Int = Int(clamped * 100)
        return "\(value)%"
    }
}

// MARK: - Category (view-layer only — inferred from a real download's filename)

enum DownloadCategory: String, CaseIterable, Identifiable, Equatable {
    case document = "Documents"
    case media = "Media"
    case archive = "Archives"
    case other = "Other"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .document: return "doc.fill"
        case .media: return "play.rectangle.fill"
        case .archive: return "archivebox.fill"
        case .other: return "questionmark.folder.fill"
        }
    }

    var accent: Color {
        switch self {
        case .document: return Color(red: 0.36, green: 0.68, blue: 0.98)
        case .media: return Color(red: 0.25, green: 0.85, blue: 0.80)
        case .archive: return Color(red: 0.98, green: 0.66, blue: 0.32)
        case .other: return Color(red: 0.6, green: 0.63, blue: 0.68)
        }
    }

    var gradient: LinearGradient {
        LinearGradient(colors: [accent, accent.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func infer(fromURL url: String) -> DownloadCategory {
        let lower: String = url.lowercased()
        if lower.hasSuffix(".pdf") || lower.hasSuffix(".docx") || lower.hasSuffix(".pages") || lower.hasSuffix(".txt") {
            return .document
        }
        let mediaSuffixes = [".mp4", ".mov", ".mp3", ".m4a", ".m4v", ".webm", ".mkv", ".ogg", ".opus", ".wav",
                             ".jpg", ".jpeg", ".png", ".gif", ".webp", ".heic"]
        if mediaSuffixes.contains(where: { lower.hasSuffix($0) }) {
            return .media
        }
        if lower.hasSuffix(".zip") || lower.hasSuffix(".rar") || lower.hasSuffix(".tar") || lower.hasSuffix(".gz") {
            return .archive
        }
        return .other
    }
}

// MARK: - DownloadState → visuals

/// MultipartDownload.swift deliberately stays `import Foundation`-only (it's
/// a reusable engine, not UI code), so the state→color/icon/label mapping
/// lives here instead, as an extension declared from a file that does
/// import SwiftUI.
private extension MultipartDownload.DownloadState {
    var accentColor: Color {
        switch self {
        case .probing:              return .gray
        case .downloading:          return Design.cyan
        case .unsupportedFallback:  return .orange
        case .paused:                return Color(red: 0.98, green: 0.78, blue: 0.32)
        case .completed:            return Color(red: 0.42, green: 0.85, blue: 0.55)
        case .failed:                return Color(red: 0.95, green: 0.35, blue: 0.35)
        }
    }

    var icon: String {
        switch self {
        case .probing:              return "questionmark.circle.fill"
        case .downloading:          return "arrow.down.circle.fill"
        case .unsupportedFallback:  return "arrow.down.circle"
        case .paused:                return "pause.circle.fill"
        case .completed:            return "checkmark.circle.fill"
        case .failed:                return "exclamationmark.triangle.fill"
        }
    }

    var label: String {
        switch self {
        case .probing:              return "PROBING"
        case .downloading:          return "DOWNLOADING"
        case .unsupportedFallback:  return "SINGLE STREAM"
        case .paused:                return "PAUSED"
        case .completed:            return "COMPLETED"
        case .failed:                return "FAILED"
        }
    }

    var isActive: Bool {
        self == .downloading || self == .unsupportedFallback
    }

    var failureMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

// MARK: - Main View

struct DownloadManagerView: View {
    @StateObject private var engine: MultipartDownloadEngine
    @StateObject private var historyStore = DownloadHistoryStore()

    @State private var selectedCategory: DownloadCategory? = nil
    @State private var expandedID: MultipartDownload.ID? = nil
    @State private var isHeroExpanded: Bool = true
    @State private var showBrowser: Bool = false
    @State private var showHistory: Bool = false
    @State private var showCobalt: Bool = false
    @State private var manualURLText: String = ""
    @State private var detectedClipboardURL: URL?
    @State private var detectedClipboardRawString: String?
    @State private var dismissedClipboardString: String?

    /// Forces this view's body to re-evaluate once a second so the hero
    /// card / stat tiles (which read across ALL downloads, not just one)
    /// stay live — see the reactivity note at the top of the file. The
    /// value itself is never read, only its change matters.
    @State private var refreshTick: Int = 0

    /// Pass the app-wide engine so downloads from the Browser tab show up
    /// here; omit it to run standalone with its own engine.
    init(engine: MultipartDownloadEngine = MultipartDownloadEngine(partCount: 4)) {
        _engine = StateObject(wrappedValue: engine)
    }

    private var filteredDownloads: [MultipartDownload] {
        guard let category = selectedCategory else { return engine.downloads }
        return engine.downloads.filter { DownloadCategory.infer(fromURL: $0.suggestedFilename) == category }
    }

    private func count(for category: DownloadCategory?) -> Int {
        guard let category = category else { return engine.downloads.count }
        return engine.downloads.filter { DownloadCategory.infer(fromURL: $0.suggestedFilename) == category }.count
    }

    private var activeCount: Int {
        engine.downloads.filter { $0.state.isActive }.count
    }

    private var totalSpeed: Double {
        engine.downloads.filter { $0.state.isActive }.reduce(0) { $0 + $1.currentSpeed }
    }

    private var totalReceivedThisSession: Double {
        engine.downloads.reduce(0) { total, download in
            total + Double(download.parts.reduce(0) { $0 + $1.bytesReceived })
        }
    }

    private var fastestActiveDownload: MultipartDownload? {
        engine.downloads.filter { $0.state.isActive }.max { $0.currentSpeed < $1.currentSpeed }
    }

    var body: some View {
        ZStack {
            backdrop

            List {
                Section {
                    header
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                    quickAddBar
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                    statTiles
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                    heroCard
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                    if detectedClipboardURL != nil {
                        clipboardBanner
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if !engine.downloads.isEmpty {
                        categorySelector
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                }

                if engine.downloads.isEmpty {
                    Section {
                        emptyState
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                } else {
                    Section {
                        ForEach(filteredDownloads) { download in
                            MultipartDownloadRowView(
                                download: download,
                                isExpanded: expandedID == download.id,
                                onTap: { toggleExpanded(download.id) }
                            )
                            .listRowInsets(EdgeInsets(top: 5, leading: 20, bottom: 5, trailing: 20))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    archiveBeforeRemoving(download)
                                    engine.remove(download)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }

                                if download.state.isActive || download.state == .paused {
                                    Button {
                                        engine.togglePause(download)
                                    } label: {
                                        Label(
                                            download.state == .paused ? "Resume" : "Pause",
                                            systemImage: download.state == .paused ? "play.fill" : "pause.fill"
                                        )
                                    }
                                    .tint(download.state == .paused ? Design.cyan : .orange)
                                }

                                if case .failed = download.state, !download.isLocal {
                                    Button {
                                        engine.retry(download)
                                    } label: {
                                        Label("Retry", systemImage: "arrow.clockwise")
                                    }
                                    .tint(Design.cyan)
                                }
                            }
                        }
                    } header: {
                        sectionHeader
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .onAppear { checkClipboardForLink() }        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            checkClipboardForLink()
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            refreshTick += 1
            syncHistory()
        }
        .fullScreenCover(isPresented: $showBrowser) {
            BrowserDownloadView(engine: engine)
        }
        .sheet(isPresented: $showHistory) {
            DownloadHistoryView(store: historyStore)
        }
        .sheet(isPresented: $showCobalt) {
            CobaltView(engine: engine, initialURL: detectedClipboardURL?.absoluteString)
        }
    }

    // MARK: - History

    /// Archives any download that has reached a terminal state (completed
    /// or failed) but hasn't been recorded yet. Removal from the live queue
    /// (swipe-to-delete) is archived separately, at delete time, since a
    /// removed download disappears from `engine.downloads` before this loop
    /// would ever see it.
    private func syncHistory() {
        for download in engine.downloads {
            switch download.state {
            case .completed where !historyStore.hasRecordedEntry(id: download.id, status: .completed):
                historyStore.record(download, status: .completed)
            case .failed where !historyStore.hasRecordedEntry(id: download.id, status: .failed):
                historyStore.record(download, status: .failed)
            default:
                break
            }
        }
    }

    private func archiveBeforeRemoving(_ download: MultipartDownload) {
        let status: DownloadHistoryEntry.Status
        switch download.state {
        case .completed: status = .completed
        case .failed:    status = .failed
        default:         status = .removed
        }
        historyStore.record(download, status: status)
    }

    private func toggleExpanded(_ id: MultipartDownload.ID) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            expandedID = (expandedID == id) ? nil : id
        }
    }

    // MARK: - Clipboard detection (real)

    private func checkClipboardForLink() {
        // `.hasStrings` avoids touching pasteboard contents (and the
        // system paste-permission prompt) when there's nothing to read.
        guard UIPasteboard.general.hasStrings,
              let raw = UIPasteboard.general.string
        else { return }

        // Copied links very often carry a trailing newline or space (Safari's
        // address bar, Messages, etc.) — `URL(string:)` fails to parse that,
        // so the banner never appeared. Trim first, same as quick-add.
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != dismissedClipboardString,
              !trimmed.contains(where: { $0.isWhitespace })
        else { return }

        // A bare domain/path (no "scheme://") was silently ignored before,
        // even though the quick-add bar accepts the same shape. Normalize
        // it the same way here instead of requiring an explicit http(s) prefix.
        let hasScheme = trimmed.contains("://")
        guard hasScheme || trimmed.contains(".") else { return }
        let normalized = hasScheme ? trimmed : "https://" + trimmed

        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, host.contains(".")
        else { return }

        withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) {
            detectedClipboardURL = url
            detectedClipboardRawString = trimmed
        }
    }

    private func addDetectedLink() {
        guard let url = detectedClipboardURL else { return }
        engine.enqueue(url: url)
        dismissedClipboardString = detectedClipboardRawString ?? url.absoluteString
        withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) {
            detectedClipboardURL = nil
            detectedClipboardRawString = nil
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func dismissClipboardBanner() {
        dismissedClipboardString = detectedClipboardRawString ?? detectedClipboardURL?.absoluteString
        withAnimation(.easeOut(duration: 0.25)) {
            detectedClipboardURL = nil
            detectedClipboardRawString = nil
        }
    }

    // MARK: - Manual quick-add

    private func submitManualURL() {
        let trimmed = manualURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normalized = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: normalized) else { return }
        engine.enqueue(url: url)
        manualURLText = ""
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: - Backdrop

    private var backdrop: some View {
        ZStack {
            LinearGradient(colors: [Design.backgroundTop, Design.backgroundBottom], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            Circle()
                .fill(Design.cyan.opacity(0.16))
                .frame(width: 340, height: 340)
                .blur(radius: 120)
                .offset(x: -140, y: -320)

            Circle()
                .fill(Design.sky.opacity(0.14))
                .frame(width: 300, height: 300)
                .blur(radius: 120)
                .offset(x: 150, y: -180)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("DOWNLOAD MANAGER")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(Design.signatureGradient)
                    .tracking(1.5)

                Text("Downloads")
                    .font(Design.display(32, weight: .heavy))
                    .foregroundColor(Design.textPrimary)
            }

            Spacer()

            HStack(spacing: 10) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showHistory = true
                } label: {
                    ZStack {
                        Circle().fill(Design.cardFill)
                        Circle().stroke(Design.cardStroke, lineWidth: 1)
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(Design.textSecondary)
                    }
                    .frame(width: 42, height: 42)
                }
                .buttonStyle(.plain)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showCobalt = true
                } label: {
                    ZStack {
                        Circle().fill(Design.cardFill)
                        Circle().stroke(Design.cardStroke, lineWidth: 1)
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(Design.textSecondary)
                    }
                    .frame(width: 42, height: 42)
                }
                .buttonStyle(.plain)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showBrowser = true
                } label: {
                    ZStack {
                        Circle().fill(Design.cardFill)
                        Circle().stroke(Design.cardStroke, lineWidth: 1)
                        Image(systemName: "safari")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(Design.textSecondary)
                    }
                    .frame(width: 42, height: 42)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    // MARK: - Quick Add

    private var quickAddBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "link")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Design.textTertiary)

            TextField("Paste a direct file link…", text: $manualURLText)
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(Design.textPrimary)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .onSubmit(submitManualURL)

            Button(action: submitManualURL) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(
                        manualURLText.trimmingCharacters(in: .whitespaces).isEmpty
                            ? AnyShapeStyle(Design.textTertiary)
                            : AnyShapeStyle(Design.signatureGradient)
                    )
            }
            .disabled(manualURLText.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Design.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous)
                .stroke(Design.cardStroke, lineWidth: 1)
        )
        .padding(.horizontal, 20)
        .padding(.top, 14)
    }

    // MARK: - Stat Tiles

    private var statTiles: some View {
        HStack(spacing: 10) {
            statTile(icon: "bolt.fill", label: "ACTIVE", value: "\(activeCount)", accent: Design.cyan)
            statTile(icon: "gauge.with.dots.needle.67percent", label: "SPEED", value: Format.speed(totalSpeed), accent: Design.sky)
            statTile(icon: "tray.and.arrow.down.fill", label: "SESSION", value: Format.size(totalReceivedThisSession), accent: Color(red: 0.98, green: 0.66, blue: 0.32))
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
    }

    private func statTile(icon: String, label: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(accent.opacity(0.16))
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(accent)
            }
            .frame(width: 30, height: 30)

            Text(value)
                .font(Design.mono(16, weight: .bold))
                .foregroundColor(Design.textPrimary)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            Text(label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(Design.textTertiary)
                .tracking(0.8)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Design.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: Design.radiusS, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Design.radiusS, style: .continuous)
                .stroke(Design.cardStroke, lineWidth: 1)
        )
    }

    // MARK: - Hero Card

    private var heroCard: some View {
        let download: MultipartDownload? = fastestActiveDownload
        let category: DownloadCategory? = download.map { DownloadCategory.infer(fromURL: $0.suggestedFilename) }
        let accent: Color = category?.accent ?? Design.textTertiary

        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                heroRing(download: download, category: category, accent: accent)

                VStack(alignment: .leading, spacing: 6) {
                    Text(download == nil ? "ALL CAUGHT UP" : "NOW DOWNLOADING")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(accent)
                        .tracking(1.2)

                    Text(download?.suggestedFilename ?? "No active downloads")
                        .font(Design.display(17, weight: .bold))
                        .foregroundColor(Design.textPrimary)
                        .lineLimit(1)

                    if let download = download {
                        HStack(spacing: 10) {
                            heroStat(icon: "speedometer", text: Format.speed(download.currentSpeed))
                            heroStat(icon: "clock.fill", text: Format.eta(download.etaSeconds))
                        }
                        .padding(.top, 2)
                    } else {
                        Text("Paste a link or browse to add one")
                            .font(.system(.caption, design: .rounded))
                            .foregroundColor(Design.textTertiary)
                    }
                }

                Spacer(minLength: 0)

                if download != nil {
                    Image(systemName: isHeroExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(Design.textTertiary)
                        .padding(.top, 4)
                }
            }
            .padding(18)
            .contentShape(Rectangle())
            .onTapGesture {
                guard download != nil else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                    isHeroExpanded.toggle()
                }
            }

            if isHeroExpanded, let download = download {
                VStack(spacing: 12) {
                    Rectangle()
                        .fill(Color.white.opacity(0.08))
                        .frame(height: 1)

                    SpeedSparkline(samples: download.speedHistory, color: accent)
                        .frame(height: 54)

                    HStack {
                        heroMetric(label: "AVG SPEED", value: Format.speed(download.averageSpeed))
                        heroMetric(label: "SIZE", value: Format.size(Double(download.totalBytes)))
                        heroMetric(label: "PROGRESS", value: Format.percent(download.progress))
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 18)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: Design.radiusL, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Design.radiusL, style: .continuous)
                .stroke(
                    LinearGradient(colors: [accent.opacity(0.6), accent.opacity(0.05)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 1.4
                )
        )
        .shadow(color: accent.opacity(0.22), radius: 22, y: 10)
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }

    private func heroRing(download: MultipartDownload?, category: DownloadCategory?, accent: Color) -> some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.08), lineWidth: 5)

            Circle()
                .trim(from: 0, to: download?.progress ?? 1)
                .stroke(
                    AngularGradient(colors: [accent.opacity(0.3), accent], center: .center),
                    style: StrokeStyle(lineWidth: 5, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))

            Image(systemName: category?.icon ?? "checkmark")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(download == nil ? AnyShapeStyle(Design.signatureGradient) : AnyShapeStyle(accent))
        }
        .frame(width: 54, height: 54)
    }

    private func heroStat(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .bold))
            Text(text)
                .font(Design.mono(11, weight: .semibold))
        }
        .foregroundColor(Design.textSecondary)
    }

    private func heroMetric(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundColor(Design.textTertiary)
                .tracking(0.6)
            Text(value)
                .font(Design.mono(12, weight: .bold))
                .foregroundColor(Design.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Clipboard Banner (real)

    private var clipboardBanner: some View {
        HStack(spacing: 13) {
            Rectangle()
                .fill(Design.signatureGradient)
                .frame(width: 3)
                .clipShape(Capsule())

            ZStack {
                Circle()
                    .fill(Design.signatureGradient.opacity(0.18))
                Image(systemName: "doc.on.clipboard.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Design.signatureGradient)
            }
            .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 2) {
                Text("Link detected on clipboard")
                    .font(.system(.caption, design: .rounded).weight(.bold))
                    .foregroundColor(Design.textPrimary)
                Text(detectedClipboardURL?.absoluteString ?? "")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(Design.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Button {
                dismissClipboardBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Design.textSecondary)
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.06))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)

            Button {
                addDetectedLink()
            } label: {
                Text("Add")
                    .font(.system(.caption, design: .rounded).weight(.bold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 8)
                    .background(Design.signatureGradient)
                    .clipShape(Capsule())
                    .shadow(color: Design.cyan.opacity(0.4), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
        }
        .padding(13)
        .background(Design.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous)
                .stroke(Design.cardStroke, lineWidth: 1)
        )
        .padding(.horizontal, 20)
        .padding(.top, 14)
    }

    // MARK: - Category Selector

    private var categorySelector: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                categoryPill(category: nil, label: "All", icon: "square.grid.2x2.fill", accent: Design.textPrimary)
                ForEach(DownloadCategory.allCases) { category in
                    categoryPill(category: category, label: category.rawValue, icon: category.icon, accent: category.accent)
                }
            }
            .padding(.horizontal, 20)
        }
        .padding(.top, 16)
        .padding(.bottom, 6)
    }

    private func categoryPill(category: DownloadCategory?, label: String, icon: String, accent: Color) -> some View {
        let isSelected: Bool = selectedCategory == category
        let count: Int = count(for: category)

        return HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
            Text(label)
                .font(.system(.caption, design: .rounded).weight(.bold))
            Text("\(count)")
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.black.opacity(isSelected ? 0.18 : 0))
                .clipShape(Capsule())
        }
        .foregroundColor(isSelected ? .black : Design.textSecondary)
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background {
            if isSelected {
                Capsule()
                    .fill(Color.white)
                    .shadow(color: accent.opacity(0.5), radius: 10, y: 4)
                    .matchedGeometryEffect(id: "categoryPill", in: categoryNamespace)
            } else {
                Capsule()
                    .fill(Design.cardFill)
                    .overlay(Capsule().stroke(Design.cardStroke, lineWidth: 1))
            }
        }
        .onTapGesture {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                selectedCategory = category
            }
        }
    }

    @Namespace private var categoryNamespace

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(Design.cardFill).frame(width: 64, height: 64)
                Image(systemName: "tray.and.arrow.down")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Design.signatureGradient)
            }
            Text("No downloads yet")
                .font(Design.display(16, weight: .bold))
                .foregroundColor(Design.textPrimary)
            Text("Paste a direct link above, use Cobalt for YouTube/TikTok/Instagram links, or tap the browser icon — files download in 4 parallel connections when the server allows it.")
                .font(.system(size: 12))
                .foregroundColor(Design.textTertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
        .padding(.bottom, 40)
    }

    // MARK: - Section Header

    private var sectionHeader: some View {
        HStack {
            Text("QUEUE")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(Design.signatureGradient)
                .tracking(1.2)
            Spacer()
            Text("\(filteredDownloads.count) ITEM\(filteredDownloads.count == 1 ? "" : "S")")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(Design.textTertiary)
        }
        .padding(.horizontal, 4)
        .padding(.top, 6)
    }
}

// MARK: - Download Row (real MultipartDownload)

struct MultipartDownloadRowView: View {
    @ObservedObject var download: MultipartDownload
    let isExpanded: Bool
    let onTap: () -> Void

    private var category: DownloadCategory {
        DownloadCategory.infer(fromURL: download.suggestedFilename)
    }

    var body: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(category.gradient)
                .frame(width: 3.5)
                .clipShape(Capsule())
                .padding(.vertical, 12)
                .padding(.trailing, 12)

            VStack(spacing: 0) {
                mainRow

                if isExpanded {
                    expandedDetail
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .background(Design.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous)
                .stroke(Design.cardStroke, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { onTap() }
    }

    private var mainRow: some View {
        HStack(spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(category.gradient.opacity(0.9))
                    .shadow(color: category.accent.opacity(0.35), radius: 8, y: 3)
                Image(systemName: category.icon)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 6) {
                Text(download.suggestedFilename)
                    .font(.system(.subheadline, design: .rounded).weight(.bold))
                    .foregroundColor(Design.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    statusChip

                    let received = Double(download.parts.reduce(0) { $0 + $1.bytesReceived })
                    Text(Format.size(received) + " / " + Format.size(Double(download.totalBytes)))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(Design.textTertiary)
                }

                if download.state == .probing {
                    Text("Checking server capabilities…")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(Design.textTertiary)
                        .padding(.top, 2)
                } else {
                    segmentedProgressBar
                }

                if let note = download.note {
                    Label(note, systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(Design.textSecondary)
                        .lineLimit(1)
                        .transition(.opacity)
                }
            }

            VStack(alignment: .trailing, spacing: 4) {
                Text(Format.percent(download.progress))
                    .font(Design.mono(13, weight: .bold))
                    .foregroundColor(Design.textPrimary)
                if download.state.isActive {
                    Text(Format.speed(download.currentSpeed))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(category.accent)
                }
            }
        }
        .padding(.vertical, 13)
        .padding(.trailing, 14)
    }

    private var statusChip: some View {
        HStack(spacing: 4) {
            Image(systemName: download.state.icon)
                .font(.system(size: 8, weight: .bold))
            Text(download.state.label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
        }
        .foregroundColor(download.state.accentColor)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(download.state.accentColor.opacity(0.14))
        .clipShape(Capsule())
    }

    /// One segment per real byte-range part — the actual 4 parallel
    /// connections racing independently, not one aggregate fill.
    private var segmentedProgressBar: some View {
        GeometryReader { geo in
            let totalWidth: CGFloat = geo.size.width
            let gap: CGFloat = 2

            HStack(spacing: gap) {
                ForEach(download.parts) { part in
                    let widthShare: CGFloat = download.totalBytes > 0
                        ? totalWidth * CGFloat(part.rangeSize) / CGFloat(download.totalBytes)
                        : totalWidth / CGFloat(max(download.parts.count, 1))

                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.07))
                        Capsule()
                            .fill(category.gradient)
                            .frame(width: max(0, widthShare * CGFloat(part.fraction)))
                    }
                    .frame(width: max(0, widthShare - gap))
                }
            }
        }
        .frame(height: 4)
        .padding(.top, 2)
    }

    private var expandedDetail: some View {
        VStack(spacing: 12) {
            Rectangle()
                .fill(Color.white.opacity(0.07))
                .frame(height: 1)

            HStack {
                detailMetric(label: "SPEED", value: Format.speed(download.currentSpeed))
                detailMetric(label: "AVG", value: Format.speed(download.averageSpeed))
                detailMetric(label: "ETA", value: Format.eta(download.etaSeconds))
                detailMetric(
                    label: download.isMultipart ? "PARTS" : "MODE",
                    value: download.isMultipart ? "\(download.parts.count)x" : "Single"
                )
            }

            if let failureMessage = download.state.failureMessage {
                Text(failureMessage)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(download.state.accentColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if download.speedHistory.isEmpty {
                Text("No speed data yet")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(Design.textTertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            } else {
                SpeedSparkline(samples: download.speedHistory, color: category.accent)
                    .frame(height: 46)
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
        .padding(.top, 2)
    }

    private func detailMetric(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundColor(Design.textTertiary)
            Text(value)
                .font(Design.mono(11, weight: .bold))
                .foregroundColor(Design.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Speed Sparkline (reusable Swift Charts component)

struct SpeedSparkline: View {
    let samples: [Double]
    let color: Color

    var body: some View {
        Chart {
            ForEach(Array(samples.enumerated()), id: \.offset) { index, value in
                LineMark(
                    x: .value("Tick", index),
                    y: .value("Speed", value)
                )
                .interpolationMethod(.catmullRom)
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))

                AreaMark(
                    x: .value("Tick", index),
                    y: .value("Speed", value)
                )
                .interpolationMethod(.catmullRom)
                .foregroundStyle(
                    LinearGradient(colors: [color.opacity(0.32), color.opacity(0)], startPoint: .top, endPoint: .bottom)
                )
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
    }
}
