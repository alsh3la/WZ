//
//  LibraryAudioPicker.swift
//  Grim
//
//  Created by rs on 22/10/2026.
//


import SwiftUI

struct LibraryAudioPicker: View {
    let language: AppLanguage
    let onPick: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var current: URL = LibraryStore.documents
    @State private var items: [LibraryEntry] = []

    private static func same(_ a: URL, _ b: URL) -> Bool {
        a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path
    }
    private var atRoot: Bool { Self.same(current, LibraryStore.documents) }
    private var title: String { atRoot ? L.t("internal_storage", language) : current.lastPathComponent }

    var body: some View {
        NavigationStack {
            List {
                if !atRoot {
                    Button { current = current.deletingLastPathComponent() } label: {
                        HStack(spacing: 14) {
                            LibraryIconTile(symbol: "arrow.turn.left.up", side: 40)
                            Text(L.t("up_one_level", language))
                                .font(.system(size: 16, weight: .medium))
                                .foregroundColor(.white)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .styledRow()
                }
                ForEach(items) { e in
                    Button {
                        if e.isDirectory { current = e.url }
                        else { onPick(e.url); dismiss() }
                    } label: {
                        HStack(spacing: 14) {
                            LibraryTile(entry: e, side: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.name)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                if !e.isDirectory {
                                    Text(ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file))
                                        .font(.system(size: 12))
                                        .foregroundColor(LibraryTheme.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                            if e.isDirectory {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(LibraryTheme.chevron)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .styledRow()
                }
                if items.isEmpty {
                    Text(L.t("no_audio_here", language))
                        .font(.subheadline)
                        .foregroundColor(LibraryTheme.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 24)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .libraryScreenBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L.t("cancel", language)) { dismiss() }
                        .foregroundColor(LibraryTheme.accent)
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
        .onAppear(perform: load)
        .onChange(of: current) { _, _ in load() }
    }

    /// Folders + audio files only.
    private func load() {
        items = LibraryStore.entries(in: current).filter { $0.isDirectory || $0.kind == .audio }
    }
}

private extension View {
    func styledRow() -> some View {
        self
            .listRowBackground(LibraryRowBackground())
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 10, leading: 30, bottom: 10, trailing: 30))
    }
}