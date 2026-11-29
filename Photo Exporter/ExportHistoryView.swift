//
//  ExportHistoryView.swift
//  Grim
//
//  Photo Export: a timeline of exports on this iPhone. A storage ring at
//  the top shows how much space exports take; each export is a glass card
//  on the timeline with its type, size, parts and check status.
//

import SwiftUI

struct ExportHistoryView: View {
    @StateObject private var viewModel = ExportHistoryViewModel()
    @State private var shareItem: ShareItem?
    @State private var pendingDeleteEntry: ExportHistoryEntry?
    @State private var deletedCount = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                GrimBackground()
                if viewModel.entries.isEmpty && !viewModel.isLoading {
                    emptyState
                } else {
                    ScrollView {
                        VStack(spacing: 22) {
                            storageCard
                            timeline
                            Text("Deleting an export doesn't change what Grim counts as backed up. Copy ZIPs to a computer or cloud storage first. \"Verified\" means every file was re-read and matched its checksum.")
                                .font(.caption2)
                                .foregroundStyle(PhotoExportTheme.tertiaryText)
                                .padding(.horizontal, 8)
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 30)
                    }
                    .scrollIndicators(.hidden)
                    .refreshable { await viewModel.refresh() }
                }
            }
            .navigationTitle("Export History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await viewModel.refresh() }
            .sensoryFeedback(.success, trigger: deletedCount)
            .sheet(item: $shareItem) { item in
                ActivityShareSheet(items: item.urls)
                    .presentationDetents([.medium, .large])
            }
            .confirmationDialog(
                "Delete this export?",
                isPresented: Binding(
                    get: { pendingDeleteEntry != nil },
                    set: { isPresented in if !isPresented { pendingDeleteEntry = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingDeleteEntry
            ) { entry in
                Button(entry.isMultiPart ? "Delete All \(entry.fileURLs.count) Parts" : "Delete", role: .destructive) {
                    Task {
                        await viewModel.delete(entry)
                        deletedCount += 1
                    }
                    pendingDeleteEntry = nil
                }
                Button("Cancel", role: .cancel) { pendingDeleteEntry = nil }
            } message: { entry in
                Text("Frees \(entry.formattedSize). This can't be undone. Photos in it stay marked as backed up, so make sure you've copied it off your iPhone first.")
            }
            .alert(
                "Couldn't delete",
                isPresented: Binding(
                    get: { viewModel.errorMessage != nil },
                    set: { if !$0 { viewModel.errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: Storage

    private var storageCard: some View {
        let free = PhotoExportPaths.availableSpace() ?? 0
        let used = viewModel.totalBytes
        let fraction = (used + free) > 0 ? Double(used) / Double(used + free) : 0
        return HStack(spacing: 18) {
            ZStack {
                GradientRing(progress: fraction, lineWidth: 10)
                VStack(spacing: 0) {
                    Text(fraction, format: .percent.precision(.fractionLength(0)))
                        .font(.system(.headline, design: .rounded).weight(.bold))
                        .foregroundStyle(.white)
                    Text("of free")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(PhotoExportTheme.tertiaryText)
                }
            }
            .frame(width: 78, height: 78)

            VStack(alignment: .leading, spacing: 4) {
                Text(used.formattedFileSize)
                    .font(.system(.title, design: .rounded).weight(.bold))
                    .foregroundStyle(PhotoExportTheme.brandGradient)
                    .contentTransition(.numericText())
                Text("used by \(viewModel.entries.count) export\(viewModel.entries.count == 1 ? "" : "s")")
                    .font(.subheadline)
                    .foregroundStyle(.white)
                Text("\(free.formattedFileSize) still free on this iPhone")
                    .font(.caption)
                    .foregroundStyle(PhotoExportTheme.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .glassCard()
        .animation(.snappy, value: used)
    }

    // MARK: Timeline

    private var timeline: some View {
        VStack(spacing: 0) {
            ForEach(Array(viewModel.entries.enumerated()), id: \.element.id) { index, entry in
                HStack(alignment: .top, spacing: 14) {
                    timelineMarker(for: entry, isFirst: index == 0, isLast: index == viewModel.entries.count - 1)
                    entryCard(entry)
                        .padding(.bottom, 14)
                }
                .transition(.asymmetric(insertion: .opacity, removal: .scale(scale: 0.9).combined(with: .opacity)))
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: viewModel.entries.map(\.id))
    }

    private func timelineMarker(for entry: ExportHistoryEntry, isFirst: Bool, isLast: Bool) -> some View {
        let color = markerColor(entry)
        return VStack(spacing: 0) {
            Rectangle()
                .fill(isFirst ? Color.clear : Color.white.opacity(0.12))
                .frame(width: 2, height: 22)
            Circle()
                .fill(color)
                .frame(width: 12, height: 12)
                .glow(color, radius: 6, opacity: 0.8)
                .overlay(Circle().strokeBorder(.white.opacity(0.6), lineWidth: 1.5))
            Rectangle()
                .fill(isLast ? Color.clear : Color.white.opacity(0.12))
                .frame(width: 2)
                .frame(maxHeight: .infinity)
        }
        .frame(width: 14)
    }

    private func markerColor(_ entry: ExportHistoryEntry) -> Color {
        if entry.verification == .failed { return PhotoExportTheme.danger }
        if entry.isIncomplete { return PhotoExportTheme.warning }
        return entry.kind == .patch ? PhotoExportTheme.teal : PhotoExportTheme.violet
    }

    private func entryCard(_ entry: ExportHistoryEntry) -> some View {
        let color = markerColor(entry)
        return Button {
            shareItem = ShareItem(urls: entry.fileURLs)
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: entry.kind == .patch ? "sparkles" : "archivebox.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(PhotoExportTheme.onAccent)
                        .frame(width: 40, height: 40)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(color))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.createdAt.formatted(.dateTime.weekday(.wide).day().month(.abbreviated)))
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text("\(entry.kindTitle) · \(entry.createdAt.formatted(date: .omitted, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(PhotoExportTheme.secondaryText)
                    }
                    Spacer(minLength: 0)
                    Menu {
                        Button {
                            shareItem = ShareItem(urls: entry.fileURLs)
                        } label: {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                        Button(role: .destructive) {
                            pendingDeleteEntry = entry
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.body.weight(.bold))
                            .foregroundStyle(PhotoExportTheme.secondaryText)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(Color.white.opacity(0.07)))
                    }
                    .accessibilityLabel("Actions")
                }

                HStack(spacing: 8) {
                    Text(entry.formattedSize)
                        .font(.system(.title3, design: .rounded).weight(.bold))
                        .foregroundStyle(.white)
                    if entry.isMultiPart {
                        GlowBadge(text: "\(entry.fileURLs.count) parts", systemImage: "square.split.2x1", color: PhotoExportTheme.azure)
                    }
                    Spacer(minLength: 0)
                    if entry.isIncomplete {
                        GlowBadge(text: "Incomplete", systemImage: "pause.fill", color: PhotoExportTheme.warning)
                    }
                    switch entry.verification {
                    case .verified:
                        GlowBadge(text: "Verified", systemImage: "checkmark.seal.fill", color: PhotoExportTheme.success)
                    case .failed:
                        GlowBadge(text: "Check failed", systemImage: "xmark.octagon.fill", color: PhotoExportTheme.danger)
                    case nil:
                        EmptyView()
                    }
                }
            }
            .padding(16)
            .glassCard(cornerRadius: 22)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                shareItem = ShareItem(urls: entry.fileURLs)
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive) {
                pendingDeleteEntry = entry
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .accessibilityHint("Shares this export")
    }

    // MARK: Empty State

    private var emptyState: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.06))
                    .frame(width: 150, height: 150)
                    .blur(radius: 30)
                Image(systemName: "archivebox.fill")
                    .font(.system(size: 54, weight: .semibold))
                    .foregroundStyle(PhotoExportTheme.brandGradient)
            }
            Text("No exports yet")
                .font(.system(.title2, design: .rounded).weight(.bold))
                .foregroundStyle(.white)
            Text("Backups you start from Export show up here, ready to share or delete.")
                .font(.subheadline)
                .foregroundStyle(PhotoExportTheme.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
    }
}
