//
//  ExportHistoryViewModel.swift
//  Grim
//
//  Created by rs on 30/07/2026.
//


//
//  ExportHistoryViewModel.swift
//  Photo Export: publishes the list of completed exports for ExportHistoryView.
//

import Foundation

@MainActor
final class ExportHistoryViewModel: ObservableObject {
    @Published var entries: [ExportHistoryEntry] = []
    @Published var isLoading = false

    private let service = ExportHistoryService()

    func refresh() async {
        isLoading = true
        entries = await service.loadEntries()
        isLoading = false
    }

    func delete(_ entry: ExportHistoryEntry) async {
        await service.delete(entry)
        entries.removeAll { $0.id == entry.id }
    }
}
