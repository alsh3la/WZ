//
//  CarFiles.swift
//  Menu tab: Car > USB Files.
//
//  The files on the car's USB stick. Every change is made by Bluetooth+ on the car (StickFiles.java there),
//  which needs Android's permission once for each stick.
//

import SwiftUI
import UniformTypeIdentifiers

/// A drive, a folder or a file on the car.
struct CarFile: Identifiable, Hashable {
    /// The drive's name and the folders below it, such as "1A2B-3C4D/Music/a.mp3".
    let place: String
    let name: String
    let title: String
    let isFolder: Bool
    let size: Int64
    /// Free room, for drives.
    let free: Int64

    var id: String { place }

    var sign: String {
        if isFolder { return "folder.fill" }
        guard let type = UTType(filenameExtension: (name as NSString).pathExtension) else { return "doc" }
        if type.conforms(to: .audio) { return "music.note" }
        if type.conforms(to: .audiovisualContent) { return "film" }
        if type.conforms(to: .image) { return "photo" }
        return "doc"
    }
}

struct CarFilesView: View {
    /// Nil for the list of drives.
    var folder: CarFile?
    var bottomInset: CGFloat = 0

    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @ObservedObject private var link = CarLink.shared

    @State private var files: [CarFile]?
    @State private var free: Int64 = 0
    /// Whether the car may change files here.
    @State private var isOpen = true
    @State private var problem: String?
    @State private var busy = false
    @State private var selecting = false
    @State private var selected: Set<CarFile> = []
    @State private var leaving: [CarFile] = []
    @State private var renaming: CarFile?
    @State private var namesFolder = false
    @State private var newName = ""
    @State private var choosingFiles = false
    @State private var clashing: [URL] = []
    @State private var fetched: URL?
    @State private var edit: CarTagEdit?

    private var accent: Color { accentManager.current.accent }

    var body: some View {
        List {
            if let s = link.sending {
                Section {
                    ProgressView(value: s.fraction) {
                        Text("Sending \(s.number) of \(s.count)").font(.subheadline.bold().monospacedDigit())
                    } currentValueLabel: {
                        Text(s.title).lineLimit(1)
                    }
                    .tint(accent)
                    Button("Stop") { link.stopSending() }
                } footer: {
                    Text("Keep Grim open until this is done.")
                }
            }
            if let note = problem ?? link.message {
                Text(note).font(.subheadline).foregroundStyle(.secondary)
            }
            if folder != nil, !isOpen {
                Text("Before the first change on this stick, the car's screen asks you to allow it.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let files {
                Section {
                    ForEach(files) { row($0) }
                } footer: {
                    if files.isEmpty {
                        Text(folder == nil ? "The car sees no drive." : "This folder is empty.")
                    } else if folder != nil, free > 0 {
                        Text("\(free.formatted(.byteCount(style: .file))) free")
                    }
                }
            } else if problem == nil {
                HStack { Spacer(); ProgressView(); Spacer() }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if selecting {
                    Button(role: .destructive) { leaving = Array(selected) } label: {
                        Text(selected.isEmpty ? "Choose what to delete" : "Delete \(selected.count)").frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(selected.isEmpty || busy)
                    .padding()
                    .background(.bar)
                }
                Color.clear.frame(height: bottomInset)
            }
        }
        .navigationTitle(folder?.title ?? "USB Files")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if folder != nil { tools } }
        .disabled(busy)
        .overlay { if busy { ProgressView().controlSize(.large) } }
        .task { await load() }
        .refreshable { await load() }
        .onChange(of: link.sending == nil) { _, ended in
            if ended { Task { await load() } }
        }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { choose(urls) }
        }
        .carTagEditor($edit) { putBack($0) }
        .fileMover(isPresented: Binding(get: { fetched != nil }, set: { if !$0 { fetched = nil } }), file: fetched) { _ in }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { !leaving.isEmpty }, set: { if !$0 { leaving = [] } }), titleVisibility: .visible) {
            // The dialog empties the list as it closes.
            let these = leaving
            Button("Delete", role: .destructive) { change { try await delete(these) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(leaving.contains(where: \.isFolder) ? "Everything inside a folder is deleted too. This can't be undone." : "This can't be undone.")
        }
        .confirmationDialog("Replace what is already there?", isPresented: Binding(get: { !clashing.isEmpty }, set: { if !$0 { clashing = [] } }),
                            titleVisibility: .visible) {
            let these = clashing
            Button("Replace", role: .destructive) { send(these, replacing: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This folder already has files with the same names. Replacing them can't be undone.")
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { file in
            TextField("Name", text: $newName).autocorrectionDisabled()
            Button("Rename") {
                let name = newName
                change { _ = try await link.send("POST", "/rename", ["at": file.place, "name": name], timeout: 60) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("New Folder", isPresented: $namesFolder) {
            TextField("Name", text: $newName)
            Button("Make") {
                let name = newName
                change { _ = try await link.send("POST", "/folder", ["at": folder?.place ?? "", "name": name]) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var deleteTitle: String {
        leaving.count == 1 ? "Delete “\(leaving[0].name)” from the car's USB?" : "Delete \(leaving.count) items from the car's USB?"
    }

    @ToolbarContentBuilder
    private var tools: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if selecting {
                Button("Done") { selecting = false; selected = [] }
            } else {
                Menu {
                    Button("Send Files Here", systemImage: "square.and.arrow.down.on.square") { choosingFiles = true }
                        .disabled(link.sending != nil)
                    Button("New Folder", systemImage: "folder.badge.plus") { newName = ""; namesFolder = true }
                    Button("Select", systemImage: "checkmark.circle") { selecting = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("More")
            }
        }
    }

    // MARK: Rows

    @ViewBuilder
    private func row(_ file: CarFile) -> some View {
        if selecting {
            let picked = selected.contains(file)
            Button {
                if picked { selected.remove(file) } else { selected.insert(file) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: picked ? "checkmark.circle.fill" : "circle").foregroundStyle(picked ? accent : .secondary)
                    label(file)
                }
            }
            .accessibilityAddTraits(picked ? .isSelected : [])
        } else if file.isFolder {
            NavigationLink { CarFilesView(folder: file, bottomInset: bottomInset) } label: { label(file) }
                .contextMenu { if folder != nil { actions(file) } }
                .swipeActions { if folder != nil { deleteButton(file) } }
        } else {
            Menu { actions(file) } label: { label(file) }
                .swipeActions { deleteButton(file) }
        }
    }

    private func label(_ file: CarFile) -> some View {
        HStack(spacing: 12) {
            Image(systemName: folder == nil ? "externaldrive.fill" : file.sign).foregroundStyle(accent).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.title).foregroundStyle(tokens.colors.textPrimary).lineLimit(2).multilineTextAlignment(.leading)
                if folder == nil {
                    Text("\(file.free.formatted(.byteCount(style: .file))) free").font(.footnote).foregroundStyle(.secondary)
                } else if !file.isFolder {
                    Text(file.size.formatted(.byteCount(style: .file))).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func actions(_ file: CarFile) -> some View {
        if !file.isFolder {
            Button("Copy to iPhone", systemImage: "square.and.arrow.down") { fetch(file) }
            if MusicTagCodec.canEdit(URL(fileURLWithPath: file.name)) {
                Button("Edit Tags and Lyrics", systemImage: "music.note") { openEditor(file) }
            }
        }
        Button("Rename", systemImage: "pencil") { newName = file.name; renaming = file }
        Button("Delete", systemImage: "trash", role: .destructive) { leaving = [file] }
    }

    private func deleteButton(_ file: CarFile) -> some View {
        // Not the destructive role: the row must stay until the person has confirmed.
        Button("Delete") { leaving = [file] }.tint(.red)
    }

    // MARK: Work

    private func load() async {
        do {
            let data = try await link.send("GET", "/files", folder.map { ["at": $0.place] } ?? [:], timeout: 60)
            let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            free = (answer["free"] as? NSNumber)?.int64Value ?? 0
            isOpen = answer["open"] as? Bool ?? true
            files = (answer["items"] as? [[String: Any]] ?? []).compactMap { item in
                guard let name = item["n"] as? String else { return nil }
                return CarFile(place: folder.map { $0.place + "/" + name } ?? name, name: name, title: item["title"] as? String ?? name,
                               isFolder: item["d"] as? Bool ?? false, size: (item["s"] as? NSNumber)?.int64Value ?? 0,
                               free: (item["free"] as? NSNumber)?.int64Value ?? 0)
            }
            selected.formIntersection(files ?? [])
            problem = nil
        } catch {
            tell(error)
        }
    }

    private func tell(_ error: Error) {
        if let r = error as? CarLink.Refused {
            problem = link.refusal(r)
        } else if !(error is CancellationError), (error as? URLError)?.code != .cancelled {
            problem = "The connection to the car was lost."
        }
    }

    /// Makes one change on the car, then reads the folder again.
    private func change(_ action: @escaping () async throws -> Void) {
        busy = true
        link.message = nil
        Task {
            var failure: Error?
            do { try await action() } catch { failure = error }
            await load()
            // Reading the folder clears the older note.
            if let failure { tell(failure) }
            busy = false
        }
    }

    private func delete(_ these: [CarFile]) async throws {
        for file in these {
            // A big folder on a slow stick takes a while.
            _ = try await link.send("DELETE", "/file", ["at": file.place], timeout: 180)
            selected.remove(file)
        }
        selecting = false
    }

    private func choose(_ urls: [URL]) {
        let there = Set((files ?? []).map { $0.name.lowercased() })
        if urls.contains(where: { there.contains($0.lastPathComponent.lowercased()) }) {
            clashing = urls
        } else {
            send(urls, replacing: false)
        }
    }

    private func send(_ urls: [URL], replacing: Bool) {
        guard let folder else { return }
        problem = nil
        link.sendFiles(urls, to: folder.place, replacing: replacing)
    }

    private func openEditor(_ file: CarFile) {
        busy = true
        Task {
            do {
                edit = try await CarTagEdit.open(file.place)
                problem = nil
            } catch {
                tell(error)
            }
            busy = false
        }
    }

    private func putBack(_ edit: CarTagEdit) {
        guard edit.wasSaved else { edit.clear(); return }
        change {
            defer { edit.clear() }
            try await edit.putBack()
        }
    }

    private func fetch(_ file: CarFile) {
        busy = true
        Task {
            do {
                fetched = try await link.fetchFile(at: file.place, name: file.name)
                problem = nil
            } catch {
                tell(error)
            }
            busy = false
        }
    }
}
