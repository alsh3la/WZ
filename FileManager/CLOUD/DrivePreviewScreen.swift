//
//  DrivePreview.swift
//  Grim
//
//  Preview a Drive file without saving it to the Library.
//  • Video / audio : streamed straight from Drive with VLC (every container, seeking works). The OAuth token
//                    travels as ?access_token= because VLC cannot send an Authorization header.
//  • Everything else (images, PDF, text, Office, Google Docs / Sheets / Slides as PDF): fetched into the temporary
//    folder and shown with QuickLook. The OS clears that folder; nothing lands in the Library.
//

import SwiftUI
import MobileVLCKit
import QuickLook
import UIKit

// MARK: - API

extension GoogleDriveAPI {
    /// Streaming URL for VLC / AVPlayer (token in the query string; valid about an hour).
    static func streamURL(_ item: DriveItem) async throws -> URL {
        let token = try await GoogleAuth.shared.validToken()
        var c = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(item.id)")!
        c.queryItems = [
            .init(name: "alt", value: "media"),
            .init(name: "supportsAllDrives", value: "true"),
            .init(name: "access_token", value: token),
        ]
        guard let url = c.url else { throw GoogleAuthError.badResponse }
        return url
    }

    /// Downloads into the temporary folder (cached per file version) and returns the local URL.
    /// Google files are exported as PDF, which previews well.
    static func previewFile(_ item: DriveItem) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DrivePreview", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var name = item.name.replacingOccurrences(of: "/", with: "-")
        let version = String((item.modifiedTime ?? "").filter(\.isNumber))
        var url: URL
        if item.isGoogleDoc {
            var c = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(item.id)/export")!
            c.queryItems = [.init(name: "mimeType", value: "application/pdf")]
            url = c.url!
            if !name.lowercased().hasSuffix(".pdf") { name += ".pdf" }
        } else {
            var c = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(item.id)")!
            c.queryItems = [.init(name: "alt", value: "media"), .init(name: "supportsAllDrives", value: "true")]
            url = c.url!
        }

        let dest = dir.appendingPathComponent("\(item.id)-\(version)-\(name)")
        if FileManager.default.fileExists(atPath: dest.path) { return dest }

        let (tmp, resp) = try await URLSession.shared.download(for: try await request(url))
        try check(resp)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }
}

// MARK: - Screen

struct DrivePreviewScreen: View {
    let item: DriveItem
    @ObservedObject var ui: DriveUI

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if item.previewKind == .media {
                DriveMediaPlayerView(item: item, topBar: { topBar })
            } else {
                DriveDocumentPreview(item: item, topBar: { topBar },
                                     onClose: close, onDownload: download, onShare: share, onInfo: info)
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: Actions (the preview is a full-screen cover: close it first, then open the next thing)

    private func close() { ui.previewItem = nil }
    private func download() { close(); ui.download(item) }
    private func share() { close(); later { ui.shareTarget = item } }
    private func info() { close(); later { ui.detailsTarget = item } }

    private func later(_ body: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: body)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.white.opacity(0.14)))
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(item.subtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.6))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Menu {
                if item.downloadable {
                    Button(action: download) { Label("Download to Library", systemImage: "arrow.down.circle") }
                }
                Button(action: share) { Label("Share Link…", systemImage: "link") }
                Button(action: info) { Label("Get Info", systemImage: "info.circle") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.white.opacity(0.14)))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}

// MARK: - Documents (QuickLook)

/// Largest non-media file the preview will fetch (bigger ones offer "Download Instead").
private let drivePreviewMaxBytes: Int64 = 250_000_000

private struct DriveDocumentPreview<Bar: View>: View {
    let item: DriveItem
    @ViewBuilder let topBar: () -> Bar
    let onClose: () -> Void
    let onDownload: () -> Void
    let onShare: () -> Void
    let onInfo: () -> Void

    private enum Phase { case loading, ready(URL), failed(String) }
    @State private var phase: Phase = .loading

    var body: some View {
        switch phase {
        case .ready(let url):
            DriveQuickLook(url: url, canDownload: item.downloadable,
                           onClose: onClose, onDownload: onDownload, onShare: onShare, onInfo: onInfo)
                .ignoresSafeArea()
        case .loading:
            VStack(spacing: 0) {
                topBar()
                Spacer()
                VStack(spacing: 14) {
                    ProgressView().tint(.white).scaleEffect(1.2)
                    Text("Loading preview…")
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundColor(.white.opacity(0.7))
                }
                Spacer()
            }
            .task { await load() }
        case .failed(let message):
            VStack(spacing: 0) {
                topBar()
                Spacer()
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 30)).foregroundColor(.orange)
                    Text(message)
                        .font(.system(size: 14)).foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                    if item.downloadable {
                        Button(action: onDownload) {
                            Text("Download Instead")
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                                .foregroundColor(.black)
                                .padding(.horizontal, 22).padding(.vertical, 10)
                                .background(Capsule().fill(Color.white))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer()
            }
        }
    }

    private func load() async {
        if !item.isGoogleDoc, item.byteSize > drivePreviewMaxBytes {
            phase = .failed("Too large to preview (\(ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file))).")
            return
        }
        do {
            let url = try await GoogleDriveAPI.previewFile(item)
            guard !Task.isCancelled else { return }
            phase = .ready(url)
        } catch {
            guard !Task.isCancelled, !DriveStore.isCancel(error) else { return }
            phase = .failed(error.localizedDescription)
        }
    }
}

/// QuickLook inside its own navigation controller: Done on the left, a "…" menu next to it.
private struct DriveQuickLook: UIViewControllerRepresentable {
    let url: URL
    let canDownload: Bool
    let onClose: () -> Void
    let onDownload: () -> Void
    let onShare: () -> Void
    let onInfo: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }

    func makeUIViewController(context: Context) -> UINavigationController {
        let ql = QLPreviewController()
        ql.dataSource = context.coordinator

        let done = UIBarButtonItem(title: "Done", style: .done, target: nil, action: nil)
        done.primaryAction = UIAction(title: "Done") { _ in onClose() }

        var actions: [UIAction] = []
        if canDownload {
            actions.append(UIAction(title: "Download to Library", image: UIImage(systemName: "arrow.down.circle")) { _ in onDownload() })
        }
        actions.append(UIAction(title: "Share Link…", image: UIImage(systemName: "link")) { _ in onShare() })
        actions.append(UIAction(title: "Get Info", image: UIImage(systemName: "info.circle")) { _ in onInfo() })
        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: UIMenu(children: actions))

        ql.navigationItem.leftBarButtonItems = [done, more]
        let nav = UINavigationController(rootViewController: ql)
        nav.overrideUserInterfaceStyle = .dark
        return nav
    }

    func updateUIViewController(_ nav: UINavigationController, context: Context) {}
}

// MARK: - Video / audio (VLC)

@MainActor
private final class DriveMediaModel: ObservableObject {
    enum Phase { case loading, playing, failed(String) }

    let player = VLCMediaPlayer()
    @Published private(set) var phase: Phase = .loading
    @Published private(set) var position: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var isPlaying = false

    private var timer: Timer?
    private var seekHoldUntil = Date.distantPast
    private var started = false

    func start(_ item: DriveItem) async {
        guard !started else { return }
        started = true
        do {
            let url = try await GoogleDriveAPI.streamURL(item)
            PlaybackEngine.activateAudioSession()
            let media = VLCMedia(url: url)
            media.addOption(":network-caching=1500")
            player.media = media
            player.play()
            let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func tick() {
        if player.state == .error { phase = .failed("Drive couldn't stream this file."); return }
        isPlaying = player.isPlaying
        let ms = Double(player.time.intValue)
        if Date() >= seekHoldUntil, ms >= 0 { position = ms / 1000 }
        let len = Double(player.media?.length.intValue ?? 0) / 1000
        if len > 0 { duration = len }
        if isPlaying, case .loading = phase { phase = .playing }
    }

    func toggle() { if player.isPlaying { player.pause() } else { player.play() } }

    func seek(to seconds: TimeInterval) {
        var t = max(0, seconds)
        if duration > 0 { t = min(t, duration) }
        position = t
        seekHoldUntil = Date().addingTimeInterval(0.8)
        player.time = VLCTime(int: Int32(min(t * 1000, Double(Int32.max))))
    }

    func skip(by seconds: TimeInterval) { seek(to: position + seconds) }

    func pause() { if player.isPlaying { player.pause() } }

    func stop() {
        timer?.invalidate()
        timer = nil
        player.stop()
        player.drawable = nil
    }
}

private struct DriveMediaPlayerView<Bar: View>: View {
    let item: DriveItem
    @ViewBuilder let topBar: () -> Bar

    @StateObject private var model = DriveMediaModel()

    private var isAudio: Bool { item.mimeType.hasPrefix("audio/") }

    var body: some View {
        ZStack {
            if !isAudio { PlayerSurface(player: model.player).ignoresSafeArea() }
            if isAudio {
                Image(systemName: "music.note")
                    .font(.system(size: 64, weight: .light))
                    .foregroundColor(.white.opacity(0.25))
            }
            VStack(spacing: 0) {
                topBar()
                Spacer()
                status
                Spacer()
                transport
                PlayerControlsBar(position: model.position, duration: model.duration,
                                  nextTitle: nil,
                                  onSeek: { model.seek(to: $0) }, onNext: {}, onInteract: {})
            }
            .background(
                LinearGradient(colors: [.black.opacity(0.6), .clear, .black.opacity(0.7)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea().allowsHitTesting(false)
            )
        }
        .task { await model.start(item) }
        .onDisappear { model.stop() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            if !isAudio { model.pause() }   // video output is gone in the background; audio files keep playing
        }
    }

    @ViewBuilder private var status: some View {
        switch model.phase {
        case .loading:
            VStack(spacing: 12) {
                ProgressView().tint(.white).scaleEffect(1.2)
                Text("Streaming from Drive…")
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.7))
            }
        case .failed(let message):
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 28)).foregroundColor(.orange)
                Text(message)
                    .font(.system(size: 14)).foregroundColor(.white)
                    .multilineTextAlignment(.center).padding(.horizontal, 40)
            }
        case .playing:
            EmptyView()
        }
    }

    private var transport: some View {
        HStack(spacing: 40) {
            round("gobackward.10", 48) { model.skip(by: -10) }
            Button { model.toggle() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 70, height: 70)
                    .background(Circle().fill(Color.white.opacity(0.18)))
            }
            .buttonStyle(.plain)
            round("goforward.10", 48) { model.skip(by: 10) }
        }
        .padding(.bottom, 10)
        .opacity(model.duration > 0 ? 1 : 0.4)
    }

    private func round(_ symbol: String, _ size: CGFloat, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
    }
}
