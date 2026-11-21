//
//  StorageSettingsView.swift
//  Grim
//
//  Settings › Storage: what GrimStore holds, single-file backup / restore, and clean-up of the
//  pre-GrimStore copies. Opened from the Discover header gear menu (sheet). Styled with BSScreen / BSCard.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct StorageSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [GrimStore.Status] = []
    @State private var totalBytes = 0
    @State private var issues: [String] = []
    @State private var pendingRestore = false

    @State private var exportURL: URL?
    @State private var importing = false
    @State private var confirmRemoveLegacy = false
    @State private var message: String?

    private let store = GrimStore.shared

    private var hasLegacy: Bool { rows.contains { $0.legacyPresent && $0.fileExists } }

    var body: some View {
        BSScreen(
            eyebrow: "SETTINGS · STORAGE",
            title: "Storage",
            backLabel: "Done",
            backSymbol: "chevron.down",
            onBack: { dismiss() }
        ) {
            summaryCard
            sectionHeader("Backup")
            backupCard
            Text("One file with your progress, Continue Watching, library (favorites, collections, posters, backdrops, Linked Sources, Season Layouts), add-ons and plugins. The Trakt cache and downloaded videos aren't included. A restore is applied the next time Grim starts; the current files are kept as a separate copy first.")
                .font(.system(size: 12))
                .foregroundColor(BS.tertiary)
                .padding(.horizontal, 4)

            sectionHeader("Saved data")
            BSCard {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                    if i > 0 { BSDivider() }
                    collectionRow(row)
                }
            }

            if hasLegacy {
                sectionHeader("Old storage")
                BSCard {
                    Button { confirmRemoveLegacy = true } label: {
                        actionRow("trash", "Remove old copies",
                                  "Your data was copied to the new storage. The old copies are kept as a safety net until you remove them.",
                                  tint: BS.red)
                    }
                    .buttonStyle(BSRowButtonStyle())
                }
            }

            if !issues.isEmpty {
                sectionHeader("Recent notes")
                BSCard {
                    ForEach(Array(issues.reversed().enumerated()), id: \.offset) { i, line in
                        if i > 0 { BSDivider() }
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 13))
                                .foregroundColor(BS.tertiary)
                            Text(line)
                                .font(.system(size: 12))
                                .foregroundColor(BS.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                    }
                }
            }
        }
        .onAppear(perform: refresh)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .data]) { result in
            switch result {
            case .success(let url):
                do {
                    let titles = try store.stageRestore(from: url)
                    message = "Ready to restore: \(titles.joined(separator: ", ")). Restart Grim to finish."
                } catch {
                    message = error.localizedDescription
                }
                refresh()
            case .failure(let error):
                message = error.localizedDescription
            }
        }
        .confirmationDialog("Remove the old copies?", isPresented: $confirmRemoveLegacy, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                let n = store.removeLegacyCopies()
                message = "Removed \(n) old cop\(n == 1 ? "y" : "ies")."
                refresh()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only copies whose data is already in the new storage are removed.")
        }
        .alert("Storage", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
        .preferredColorScheme(.dark)
    }

    // MARK: Cards

    private var summaryCard: some View {
        BSCard {
            HStack(spacing: 12) {
                iconBadge("internaldrive")
                VStack(alignment: .leading, spacing: 3) {
                    Text(Self.size(totalBytes))
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .monospacedDigit()
                    Text("\(rows.filter(\.fileExists).count) of \(rows.count) collections saved · includes each file's previous copy")
                        .font(.system(size: 12))
                        .foregroundColor(BS.tertiary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
        }
    }

    private var backupCard: some View {
        BSCard {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                do { exportURL = try store.exportBackup() }
                catch { message = error.localizedDescription }
            } label: {
                actionRow("square.and.arrow.up", "Make backup file", "Everything above in one .json file")
            }
            .buttonStyle(BSRowButtonStyle())

            if let exportURL {
                BSDivider()
                ShareLink(item: exportURL) {
                    actionRow("doc.badge.arrow.up", "Share \(exportURL.lastPathComponent)", "Save to Files, AirDrop, Drive…")
                }
                .buttonStyle(BSRowButtonStyle())
            }

            BSDivider()
            Button { importing = true } label: {
                actionRow("square.and.arrow.down", "Restore from backup…", "Pick a Grim backup file")
            }
            .buttonStyle(BSRowButtonStyle())

            if pendingRestore {
                BSDivider()
                HStack(spacing: 12) {
                    iconBadge("arrow.clockwise", tint: .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Restart Grim to finish restoring")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.orange)
                        Text("The backup is applied before anything loads.")
                            .font(.system(size: 12))
                            .foregroundColor(BS.tertiary)
                    }
                    Spacer(minLength: 8)
                    Button("Cancel") {
                        store.cancelPendingRestore()
                        refresh()
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(BS.red)
                }
                .padding(12)
            }
        }
    }

    private func collectionRow(_ row: GrimStore.Status) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(statusColor(row))
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.key.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(detail(row))
                    .font(.system(size: 11))
                    .foregroundColor(BS.tertiary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Text(Self.size(row.meta?.bytes ?? 0))
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundColor(BS.secondary)
                .monospacedDigit()
        }
        .padding(12)
    }

    // MARK: Pieces

    private func actionRow(_ symbol: String, _ title: String, _ subtitle: String, tint: Color = BS.link) -> some View {
        HStack(spacing: 12) {
            iconBadge(symbol, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(tint == BS.red ? BS.red : .white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundColor(BS.tertiary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(BS.tertiary)
        }
        .padding(12)
        .contentShape(Rectangle())
    }

    private func iconBadge(_ symbol: String, tint: Color = BS.link) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(tint)
            .frame(width: 34, height: 34)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06)))
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.2)
            .foregroundColor(BS.tertiary)
            .padding(.horizontal, 4)
    }

    private func statusColor(_ row: GrimStore.Status) -> Color {
        if (row.meta?.corruptCopies ?? 0) > 0 { return .orange }
        if row.fileExists { return .green }
        return row.legacyPresent ? .yellow : BS.tertiary
    }

    private func refresh() {
        store.flush()
        rows = store.status()
        totalBytes = store.totalBytes()
        issues = store.issues
        pendingRestore = store.hasPendingRestore
    }

    private func detail(_ row: GrimStore.Status) -> String {
        var bits: [String] = []
        if !row.fileExists {
            bits.append(row.legacyPresent ? "In old storage (moves on first use)" : "Empty")
        } else if let last = row.meta?.lastWrite {
            bits.append("Saved \(last.formatted(.relative(presentation: .named)))")
        }
        if let v = row.meta?.version { bits.append("v\(v)") }
        if let restored = row.meta?.restoredAt { bits.append("restored \(restored.formatted(date: .abbreviated, time: .omitted))") }
        if let c = row.meta?.corruptCopies, c > 0 { bits.append("\(c) unreadable cop\(c == 1 ? "y" : "ies") kept") }
        if row.fileExists, row.legacyPresent { bits.append("old copy kept") }
        return bits.joined(separator: " · ")
    }

    private static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
