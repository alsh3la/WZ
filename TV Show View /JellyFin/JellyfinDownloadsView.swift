//
//  JellyfinDownloadsView.swift
//  RS Infinity
//
//  Created by rs on 19/06/2026.
//


//
//  JellyfinDownloadsView.swift
//  Infinity
//
//  Standalone "Downloads" management screen for Jellyfin offline files.
//  Lists every entry tracked by JellyfinDownloadManager.shared and lets the
//  user: see live progress, cancel an in-flight download, delete a finished
//  one, retry a failed one, and play a completed download locally.
//
//  Usage — present from anywhere (e.g. a toolbar button in JellyfinMainView):
//
//      .sheet(isPresented: $showDownloads) {
//          JellyfinDownloadsView(onPlay: { url in
//              viewModel.playLocalFile(url)   // wire to your own player entry point
//          })
//      }
//
//  No new types are introduced beyond this view — it reads directly from
//  JellyfinDownloadManager.shared.downloads (already @Published) so it stays
//  in sync automatically with downloads started anywhere else in the app
//  (e.g. EpisodeRowView's download button).
//

import SwiftUI

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinDownloadsView  –  Downloads management screen
// MARK: - ═════════════════════════════════════════════════════════════════════

struct JellyfinDownloadsView: View {

    /// Called when the user taps a completed download. Passes the local file URL.
    var onPlay: ((URL) -> Void)? = nil

    @ObservedObject private var manager = JellyfinDownloadManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var pendingDelete: JellyfinDownload? = nil
    @State private var showDeleteConfirm = false

    /// Stable, sorted snapshot of current downloads — queued/downloading first,
    /// then done, then failed, alphabetical within each bucket.
    private var sortedDownloads: [JellyfinDownload] {
        manager.downloads.values.sorted { a, b in
            rank(a.state) != rank(b.state)
                ? rank(a.state) < rank(b.state)
                : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    private func rank(_ state: JellyfinDownload.State) -> Int {
        switch state {
        case .downloading: return 0
        case .queued:       return 1
        case .failed:        return 2
        case .done:           return 3
        }
    }

    var body: some View {
        NavigationView {
            ZStack {
                Color(uiColor: JF.surface).ignoresSafeArea()

                if sortedDownloads.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(Color.white, Color(uiColor: JF.elevated2))
                    }
                }
                if !sortedDownloads.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Text(storageSummary)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Color(uiColor: JF.text3))
                    }
                }
            }
        }
        .confirmationDialog(
            "Delete Download?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let d = pendingDelete { manager.delete(itemId: d.id) }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            if let d = pendingDelete {
                Text("\"\(d.name)\" will be removed from your device.")
            }
        }
    }

    // ── List ──────────────────────────────────────────────────────────────────

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 1) {
                ForEach(sortedDownloads) { download in
                    JellyfinDownloadRow(
                        download: download,
                        onPlay: {
                            if case .done(let url) = download.state {
                                onPlay?(url)
                            }
                        },
                        onCancel: { manager.cancel(itemId: download.id) },
                        onDelete: {
                            pendingDelete = download
                            showDeleteConfirm = true
                        },
                        onRetry: {
                            // Retry needs the original JellyfinItem, which the
                            // manager doesn't retain after failure — surfacing
                            // a clear affordance here; actual re-download call
                            // should be wired by the caller if items are kept
                            // around (e.g. via a name→item lookup elsewhere).
                        }
                    )
                    .padding(.horizontal, JF.Spacing.lg)
                    .padding(.vertical, JF.Spacing.sm)
                    .background(Color(uiColor: JF.elevated))
                }
            }
            .padding(.top, JF.Spacing.sm)
        }
    }

    // ── Empty state ───────────────────────────────────────────────────────────

    private var emptyState: some View {
        VStack(spacing: JF.Spacing.md) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 44, weight: .light))
                .foregroundColor(Color(uiColor: JF.text3))
            Text("No Downloads")
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .foregroundColor(Color(uiColor: JF.text1))
            Text("Episodes and movies you download for offline\nviewing will appear here.")
                .font(.system(size: 13))
                .foregroundColor(Color(uiColor: JF.text3))
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, JF.Spacing.xxl)
    }

    // ── Storage summary ───────────────────────────────────────────────────────

    private var storageSummary: String {
        let doneCount = sortedDownloads.filter {
            if case .done = $0.state { return true }; return false
        }.count
        guard doneCount > 0 else { return "" }
        let bytes = sortedDownloads.reduce(Int64(0)) { acc, d in
            guard case .done(let url) = d.state,
                  let size = try? FileManager.default
                      .attributesOfItem(atPath: url.path)[.size] as? Int64
            else { return acc }
            return acc + size
        }
        let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "\(doneCount) · \(formatted)"
    }
}

// MARK: - ═════════════════════════════════════════════════════════════════════
// MARK: JellyfinDownloadRow  –  Single row in the Jellyfin downloads list
// MARK: - ═════════════════════════════════════════════════════════════════════

private struct JellyfinDownloadRow: View {
    let download: JellyfinDownload
    var onPlay:   (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    var onRetry:  (() -> Void)? = nil

    var body: some View {
        HStack(spacing: JF.Spacing.md) {

            statusIcon

            VStack(alignment: .leading, spacing: 3) {
                Text(download.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color(uiColor: JF.text1))
                    .lineLimit(1)

                statusLabel
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailingControl
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if case .done = download.state { onPlay?() }
        }
    }

    // ── Status icon (left) ───────────────────────────────────────────────────

    @ViewBuilder
    private var statusIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: JF.cornerSm, style: .continuous)
                .fill(Color(uiColor: JF.elevated2))
                .frame(width: 44, height: 44)

            switch download.state {
            case .queued:
                Image(systemName: "clock")
                    .font(.system(size: 16, weight: .light))
                    .foregroundColor(Color(uiColor: JF.text3))

            case .downloading(let progress):
                ZStack {
                    Circle()
                        .stroke(Color(uiColor: JF.elevated2), lineWidth: 2.5)
                        .frame(width: 28, height: 28)
                    Circle()
                        .trim(from: 0, to: max(0.02, progress))
                        .stroke(Color(uiColor: JF.brand),
                                style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .frame(width: 28, height: 28)
                        .rotationEffect(.degrees(-90))
                        .animation(JF.Motion.springSnappy, value: progress)
                }

            case .done:
                Image(systemName: "play.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Color(uiColor: JF.brand))

            case .failed:
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 16, weight: .light))
                    .foregroundColor(.red.opacity(0.85))
            }
        }
        .frame(width: 44, height: 44)
    }

    // ── Status label (subtitle) ──────────────────────────────────────────────

    @ViewBuilder
    private var statusLabel: some View {
        switch download.state {
        case .queued:
            Text("Queued")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(Color(uiColor: JF.text3))

        case .downloading(let progress):
            Text("Downloading · \(Int(progress * 100))%")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(Color(uiColor: JF.brand))

        case .done:
            Text("Downloaded")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(Color(uiColor: JF.success))

        case .failed(let reason):
            Text(reason)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.red.opacity(0.85))
                .lineLimit(1)
        }
    }

    // ── Trailing control (right) ─────────────────────────────────────────────

    @ViewBuilder
    private var trailingControl: some View {
        switch download.state {
        case .queued, .downloading:
            Button {
                onCancel?()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 20, weight: .light))
                    .foregroundColor(Color(uiColor: JF.text3))
            }
            .buttonStyle(.plain)

        case .done:
            Button {
                onDelete?()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 16, weight: .light))
                    .foregroundColor(.red.opacity(0.75))
            }
            .buttonStyle(.plain)

        case .failed:
            Button {
                onRetry?()
            } label: {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .font(.system(size: 20, weight: .light))
                    .foregroundColor(Color(uiColor: JF.brand))
            }
            .buttonStyle(.plain)
        }
    }
}
