//
//  ExportHistoryViewModel.swift
//  Grim
//
//  Photo Export: publishes the list of exports for ExportHistoryView.
//

import Foundation

@MainActor
final class ExportHistoryViewModel: ObservableObject {
    @Published private(set) var entries: [ExportHistoryEntry] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?

    private let service = ExportHistoryService()

    var totalBytes: Int64 { entries.reduce(0) { $0 + $1.totalBytes } }

    func refresh() async {
        isLoading = true
        entries = await service.loadEntries()
        isLoading = false
    }

    func delete(_ entry: ExportHistoryEntry) async {
        let failed = await service.delete(entry)
        if !failed.isEmpty {
            errorMessage = "Couldn't delete \(failed.count) file\(failed.count == 1 ? "" : "s"). Try again, or remove them in the Files app."
        }
        await refresh()
    }
}
