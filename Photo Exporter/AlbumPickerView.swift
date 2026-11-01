//
//  AlbumPickerView.swift
//  Grim
//
//  Created by rs on 30/07/2026.
//


//
//  AlbumPickerView.swift
//  Photo Export: album selection sheet.
//

import SwiftUI

struct AlbumPickerView: View {
    let albums: [PhotoExportAlbum]
    let selected: PhotoExportAlbum
    let onSelect: (PhotoExportAlbum) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(albums) { album in
                Button {
                    onSelect(album)
                } label: {
                    HStack {
                        Text(album.title)
                            .foregroundColor(.primary)
                        Spacer()
                        if album.id == selected.id {
                            Image(systemName: "checkmark")
                                .foregroundColor(.blue)
                        }
                    }
                }
            }
            .navigationTitle("Choose Album")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
