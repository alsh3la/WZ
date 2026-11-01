//
//  ExportHistoryView.swift
//  Grim
//
//  Created by rs on 30/07/2026.
//


//
//  ExportHistoryView.swift
//  Photo Export: list of completed exports with delete and share, matching
//  the dark theme of PhotoExportView / MenuView.
//

import SwiftUI

struct ExportHistoryView: View {
    @StateObject private var viewModel = ExportHistoryViewModel()
    @State private var shareEntry: ExportHistoryEntry?
    @State private var pendingDeleteEntry: ExportHistoryEntry?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.entries.isEmpty && !viewModel.isLoading {
                    emptyState
                } else {
                    List {
                        ForEach(viewModel.entries) { entry in
                            row(for: entry)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Export History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await viewModel.refresh() }
            .refreshable { await viewModel.refresh() }
            .sheet(item: $shareEntry) { entry in
                ActivityShareSheet(items: entry.fileURLs)
            }
            .confirmationDialog(
                "Delete this export?",
                isPresented: Binding(
                    get: { pendingDeleteEntry != nil },
                    set: { isPresented in if !isPresented { pendingDeleteEntry = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    if let entry = pendingDeleteEntry {
                        Task { await viewModel.delete(entry) }
                    }
                    pendingDeleteEntry = nil
                }
                Button("Cancel", role: .cancel) { pendingDeleteEntry = nil }
            } message: {
                if let entry = pendingDeleteEntry {
                    Text(entry.isMultiPart ? "This removes all \(entry.fileURLs.count) parts. This can't be undone." : "This can't be undone.")
                }
            }
        }
    }

    // MARK: Row

    private func row(for entry: ExportHistoryEntry) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.blue.opacity(0.15))
                    .frame(width: 40, height: 40)
                Image(systemName: "doc.zipper")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundColor(.blue)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(subtitle(for: entry))
                    .font(.system(size: 12))
                    .foregroundColor(.gray)
            }

            Spacer()

            Button {
                shareEntry = entry
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .foregroundColor(.blue)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 8)
        .listRowBackground(Color(red: 0.11, green: 0.11, blue: 0.12))
        .listRowSeparatorTint(Color.white.opacity(0.08))
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                pendingDeleteEntry = entry
            } label: {
                Label("Delete", systemImage: "trash")
            }

            Button {
                shareEntry = entry
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .tint(.blue)
        }
    }

    private func subtitle(for entry: ExportHistoryEntry) -> String {
        var parts = [entry.formattedSize, entry.createdAt.formatted(date: .abbreviated, time: .shortened)]
        if entry.isMultiPart {
            parts.append("\(entry.fileURLs.count) parts")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Empty State

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 34))
                .foregroundColor(.gray)
            Text("No exports yet")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white)
            Text("Backups you start from this screen will show up here.")
                .font(.system(size: 13))
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
