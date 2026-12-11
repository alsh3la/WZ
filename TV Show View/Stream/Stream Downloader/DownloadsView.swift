//
//  DownloadsRoute.swift
//  Grim
//
//  Created by rs on 21/11/2026.
//


//
//  DownloadsView.swift
//  Grim
//
//  Library › Downloads: offline episodes and movies (DownloadManager). Play, pause / resume, retry, delete.
//  Pushed from My Library with `DownloadsRoute`.
//

import SwiftUI
import UIKit

struct DownloadsRoute: Hashable {}

struct DownloadsView: View {
    @Environment(StreamingHub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @Environment(\.streamBottomInset) private var bottomInset
    @State private var deleteTarget: DownloadRecord?
    @State private var confirmClear = false
    @State private var allowCellular = DownloadManager.shared.allowsCellular

    private var manager: DownloadManager { DownloadManager.shared }

    private var active: [DownloadRecord] { manager.list.filter { $0.state != .done } }
    private var ready: [DownloadRecord] {
        manager.list.filter { $0.state == .done }
            .sorted { ($0.showName, $0.season, $0.number) < ($1.showName, $1.season, $1.number) }
    }

    var body: some View {
        BSScreen(eyebrow: "LIBRARY · OFFLINE", title: "Downloads", onBack: { dismiss() }) {
            summaryCard
            if manager.records.isEmpty {
                BSEmpty(symbol: "arrow.down.circle",
                        text: "No downloads yet. While a title plays, tap the download button in the player's top bar.")
            } else {
                if !active.isEmpty {
                    sectionHeader("Downloading")
                    BSCard {
                        ForEach(Array(active.enumerated()), id: \.element.id) { i, r in
                            if i > 0 { BSDivider() }
                            row(r)
                        }
                    }
                }
                if !ready.isEmpty {
                    sectionHeader("Ready to watch") {
                        Button("Delete All") { confirmClear = true }
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(BS.red)
                    }
                    BSCard {
                        ForEach(Array(ready.enumerated()), id: \.element.id) { i, r in
                            if i > 0 { BSDivider() }
                            row(r)
                        }
                    }
                }
            }
            Color.clear.frame(height: bottomInset)
        }
        .swipeBack()
        .confirmationDialog("Delete \"\(deleteTarget?.displayName ?? "download")\"?",
                            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let t = deleteTarget { withAnimation { manager.delete(t.id) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Watch progress is kept.")
        }
        .confirmationDialog("Delete every finished download?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Delete All", role: .destructive) { withAnimation { manager.deleteAllFinished() } }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Summary

    private var summaryCard: some View {
        BSCard {
            HStack(spacing: 12) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(BS.link)
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(ready.count) ready · \(Self.size(manager.usedBytes))")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                    Text(DownloadFiles.freeSpace().map { "\(Self.size($0)) free on this device" } ?? "Saved in Files › Grim › \(DownloadFiles.folderName)")
                        .font(.system(size: 12))
                        .foregroundColor(BS.tertiary)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            BSDivider()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Use cellular data")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                    Text(allowCellular ? "Downloads use Wi-Fi or cellular." : "Downloads wait for Wi-Fi.")
                        .font(.system(size: 12))
                        .foregroundColor(BS.tertiary)
                }
                Spacer()
                Toggle("", isOn: $allowCellular)
                    .labelsHidden()
                    .tint(BS.toggleTint)
                    .onChange(of: allowCellular) { _, on in manager.allowsCellular = on }
            }
            .padding(12)
        }
    }

    // MARK: Row

    private func row(_ r: DownloadRecord) -> some View {
        HStack(spacing: 12) {
            PosterImage(url: r.thumbnail ?? r.poster, title: r.showName)
                .aspectRatio(16.0 / 9.0, contentMode: .fill)
                .frame(width: 86, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
            VStack(alignment: .leading, spacing: 4) {
                Text(r.displayName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                if !r.isMovie {
                    Text(r.title)
                        .font(.system(size: 12))
                        .foregroundColor(BS.secondary)
                        .lineLimit(1)
                }
                status(r)
            }
            Spacer(minLength: 8)
            control(r)
        }
        .padding(12)
        .contentShape(Rectangle())
        .onTapGesture { if r.state == .done { play(r) } }
        .contextMenu {
            if r.state == .done {
                Button { play(r) } label: { Label("Play", systemImage: "play.fill") }
            }
            Button(role: .destructive) { deleteTarget = r } label: {
                Label(r.state == .done ? "Delete Download" : "Cancel Download", systemImage: "trash")
            }
        }
    }

    @ViewBuilder private func status(_ r: DownloadRecord) -> some View {
        switch r.state {
        case .done:
            Text("\(Self.size(max(r.total, r.bytes))) · \(r.server)")
                .font(.system(size: 11)).foregroundColor(BS.tertiary).lineLimit(1)
        case .downloading, .paused:
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: r.fraction)
                    .tint(r.state == .paused ? BS.tertiary : BS.link)
                Text(progressText(r))
                    .font(.system(size: 11)).foregroundColor(BS.tertiary).monospacedDigit().lineLimit(1)
            }
        case .failed:
            Text(r.error ?? "Download failed.")
                .font(.system(size: 11)).foregroundColor(.orange).lineLimit(2)
        }
    }

    private func progressText(_ r: DownloadRecord) -> String {
        let done = Self.size(r.bytes)
        let part = r.total > 0 ? "\(done) of \(Self.size(r.total)) · \(Int(r.fraction * 100))%" : done
        return r.state == .paused ? "Paused · " + part : part
    }

    @ViewBuilder private func control(_ r: DownloadRecord) -> some View {
        switch r.state {
        case .done:
            roundButton("play.fill", tint: .black, fill: Color.white) { play(r) }
                .accessibilityLabel("Play")
        case .downloading:
            roundButton("pause.fill") { manager.pause(r.id) }
                .accessibilityLabel("Pause")
        case .paused, .failed:
            roundButton(r.state == .failed ? "arrow.clockwise" : "arrow.down") { manager.resume(r.id) }
                .accessibilityLabel(r.state == .failed ? "Retry" : "Resume")
        }
    }

    private func roundButton(_ symbol: String, tint: Color = BS.link, fill: Color = Color.white.opacity(0.08),
                             action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(tint)
                .frame(width: 36, height: 36)
                .background(Circle().fill(fill))
        }
        .buttonStyle(.plain)
    }

    private func sectionHeader(_ title: String) -> some View {
        sectionHeader(title) { EmptyView() }
    }

    private func sectionHeader<T: View>(_ title: String, @ViewBuilder trailing: () -> T) -> some View {
        HStack {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.2)
                .foregroundColor(BS.tertiary)
            Spacer()
            trailing()
        }
        .padding(.horizontal, 4)
    }

    // MARK: Play

    /// Plays from the file. The queue is the other downloaded episodes of the same show, so Next works offline.
    private func play(_ r: DownloadRecord) {
        let siblings = manager.list
            .filter { $0.mediaID == r.mediaID && $0.addonID == r.addonID && $0.state == .done }
            .sorted { ($0.season, $0.number) < ($1.season, $1.number) }
        let detail = MediaDetail(itemID: r.mediaID, type: r.type, name: r.showName, overview: "",
                                 poster: r.poster, background: r.thumbnail, genres: [], releaseInfo: nil,
                                 episodes: siblings.map(\.episode), addonID: r.addonID)
        hub.play(r.episode, in: detail)
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}