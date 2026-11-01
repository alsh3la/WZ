//
//  DownloadHistory.swift
//  Grim
//
//  Created by rs on 29/07/2026.
//


//
//  DownloadHistory.swift
//  Persisted download history — survives removal from the live queue and
//  app relaunch. A lightweight Codable snapshot of a MultipartDownload at
//  the moment it completes, fails, or gets swiped away, since
//  MultipartDownload itself is a class and isn't (and shouldn't be) Codable.
//

import SwiftUI

// MARK: - Model

struct DownloadHistoryEntry: Identifiable, Codable, Equatable {
    let id: UUID
    let filename: String
    let destinationPath: String
    let totalBytes: Int64
    let dateRecorded: Date
    let status: Status

    enum Status: String, Codable {
        case completed
        case failed
        case removed   // deleted from the queue while active/paused/incomplete
    }

    var destinationURL: URL { URL(fileURLWithPath: destinationPath) }

    var fileStillExists: Bool {
        FileManager.default.fileExists(atPath: destinationPath)
    }
}

// MARK: - Store

@MainActor
final class DownloadHistoryStore: ObservableObject {
    @Published private(set) var entries: [DownloadHistoryEntry] = []

    private let storageURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("downloadHistory.json")
    }()

    init() { load() }

    /// Inserts or updates the entry for `download`. Called once per
    /// terminal transition (completed/failed) and once when the user
    /// removes an item from the live queue.
    func record(_ download: MultipartDownload, status: DownloadHistoryEntry.Status) {
        let entry = DownloadHistoryEntry(
            id: download.id,
            filename: download.suggestedFilename,
            destinationPath: download.destinationURL.path,
            totalBytes: download.totalBytes,
            dateRecorded: Date(),
            status: status
        )
        if let idx = entries.firstIndex(where: { $0.id == download.id }) {
            entries[idx] = entry
        } else {
            entries.insert(entry, at: 0)
        }
        save()
    }

    func hasRecordedEntry(id: MultipartDownload.ID, status: DownloadHistoryEntry.Status) -> Bool {
        entries.contains { $0.id == id && $0.status == status }
    }

    func delete(_ entry: DownloadHistoryEntry, deleteFile: Bool = false) {
        entries.removeAll { $0.id == entry.id }
        if deleteFile {
            try? FileManager.default.removeItem(atPath: entry.destinationPath)
        }
        save()
    }

    func clearAll(deleteFiles: Bool = false) {
        if deleteFiles {
            for entry in entries {
                try? FileManager.default.removeItem(atPath: entry.destinationPath)
            }
        }
        entries.removeAll()
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([DownloadHistoryEntry].self, from: data)
        else { return }
        entries = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: storageURL, options: .atomic)
    }
}

// MARK: - Sheet

struct DownloadHistoryView: View {
    @ObservedObject var store: DownloadHistoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var showClearConfirm = false

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(colors: [Design.backgroundTop, Design.backgroundBottom], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()

                if store.entries.isEmpty {
                    emptyState
                } else {
                    List {
                        ForEach(store.entries) { entry in
                            HistoryRow(entry: entry)
                                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        store.delete(entry, deleteFile: true)
                                    } label: {
                                        Label("Delete File", systemImage: "trash")
                                    }
                                    Button {
                                        store.delete(entry)
                                    } label: {
                                        Label("Clear", systemImage: "xmark")
                                    }
                                    .tint(.gray)
                                }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Done") { dismiss() }
                        .foregroundColor(Design.textPrimary)
                }
                if !store.entries.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            showClearConfirm = true
                        } label: {
                            Image(systemName: "trash")
                        }
                        .foregroundColor(Design.textSecondary)
                    }
                }
            }
            .confirmationDialog("Clear History", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("Clear History Only", role: .destructive) { store.clearAll(deleteFiles: false) }
                Button("Clear History and Delete Files", role: .destructive) { store.clearAll(deleteFiles: true) }
                Button("Cancel", role: .cancel) {}
            }
        }
        .preferredColorScheme(.dark)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(Design.cardFill).frame(width: 64, height: 64)
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Design.signatureGradient)
            }
            Text("No history yet")
                .font(Design.display(16, weight: .bold))
                .foregroundColor(Design.textPrimary)
            Text("Completed, failed, and removed downloads show up here.")
                .font(.system(size: 12))
                .foregroundColor(Design.textTertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 100)
    }
}

private struct HistoryRow: View {
    let entry: DownloadHistoryEntry

    private var category: DownloadCategory { DownloadCategory.infer(fromURL: entry.filename) }

    private var statusColor: Color {
        switch entry.status {
        case .completed: return Color(red: 0.42, green: 0.85, blue: 0.55)
        case .failed:    return Color(red: 0.95, green: 0.35, blue: 0.35)
        case .removed:   return Design.textTertiary
        }
    }

    private var statusIcon: String {
        switch entry.status {
        case .completed: return "checkmark.circle.fill"
        case .failed:    return "exclamationmark.triangle.fill"
        case .removed:   return "trash.circle.fill"
        }
    }

    private var statusLabel: String {
        switch entry.status {
        case .completed: return "COMPLETED"
        case .failed:    return "FAILED"
        case .removed:   return "REMOVED"
        }
    }

    var body: some View {
        HStack(spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(category.gradient.opacity(entry.fileStillExists ? 0.9 : 0.35))
                Image(systemName: category.icon)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 6) {
                Text(entry.filename)
                    .font(.system(.subheadline, design: .rounded).weight(.bold))
                    .foregroundColor(Design.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: statusIcon).font(.system(size: 8, weight: .bold))
                        Text(statusLabel).font(.system(size: 9, weight: .bold, design: .monospaced))
                    }
                    .foregroundColor(statusColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(statusColor.opacity(0.14))
                    .clipShape(Capsule())

                    Text(Format.size(Double(entry.totalBytes)))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(Design.textTertiary)
                }

                Text(entry.dateRecorded, style: .relative)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(Design.textTertiary)
            }

            Spacer()

            if !entry.fileStillExists {
                Image(systemName: "exclamationmark.icloud")
                    .font(.system(size: 13))
                    .foregroundColor(Design.textTertiary)
            }
        }
        .padding(13)
        .background(Design.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous)
                .stroke(Design.cardStroke, lineWidth: 1)
        )
    }
}
