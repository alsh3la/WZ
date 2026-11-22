//
//  ThunderDuplicatesView.swift
//  Find identical files (size → partial hash → SHA-256), choose what to keep, then clean up
//  through the normal preview (confirm with count, undoable, items go to the Library Trash).
//

import SwiftUI

struct ThunderDuplicatesView: View {
    let context: ThunderContext
    @Binding var path: [ThunderRoute]

    @State private var model = ThunderModel.shared
    @State private var wholeLibrary = false
    @State private var strategy: ThunderKeepStrategy = .oldest
    @State private var groups: [ThunderDuplicateGroup]?
    @State private var scanning = false
    @State private var status = ThunderDuplicateStatus()
    @State private var task: Task<Void, Never>?

    private var roots: [URL] { wholeLibrary ? [ThunderPaths.documents] : [context.folder] }
    private var wasted: Int64 { (groups ?? []).filter { $0.keep != nil }.reduce(0) { $0 + $1.wasted } }
    private var removable: Int { (groups ?? []).reduce(0) { $0 + $1.removable.count } }

    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 12) {
                LibraryHeader(eyebrow: "Thunder", title: "Duplicates")
                Text(groups == nil ? "Finds files with identical content, whatever their names."
                                   : "\((groups ?? []).count) sets · \(ThunderFormat.files(removable)) to remove · \(ThunderFormat.bytes(wasted))")
                    .font(.subheadline).foregroundColor(LibraryTheme.secondary)
            }
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 8, trailing: 18))

            Section {
                Picker("Search", selection: $wholeLibrary) {
                    Text(ThunderFormat.folderTitle(context.folder)).tag(false)
                    Text("Whole Library").tag(true)
                }
                .listRowBackground(LibraryTheme.card)
                Picker("Keep", selection: $strategy) {
                    ForEach(ThunderKeepStrategy.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .listRowBackground(LibraryTheme.card)
                .onChange(of: strategy) { _, s in reapply(s) }
                Button { scanning ? stop() : scan() } label: {
                    HStack {
                        if scanning { ProgressView().tint(LibraryTheme.accent).padding(.trailing, 4) }
                        Text(scanning ? "Stop · \(status.text)" : (groups == nil ? "Find Duplicates" : "Scan Again"))
                            .font(.body.weight(.semibold))
                    }
                }
                .listRowBackground(LibraryTheme.card)
            }

            if let groups {
                if groups.isEmpty {
                    OrbitEmptyState(symbol: "checkmark", title: "No duplicates", detail: "Every file here is unique.", tint: ThunderTokens.success)
                        .frame(maxWidth: .infinity).padding(.top, 20)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                ForEach(groups) { g in
                    Section {
                        ForEach(g.files) { f in fileRow(g, f) }
                    } header: {
                        HStack {
                            Text("\(g.files.count) × \(ThunderFormat.bytes(g.size))")
                            Spacer()
                            Text("\(ThunderFormat.bytes(g.wasted)) extra")
                        }
                        .font(.footnote.weight(.semibold)).foregroundColor(LibraryTheme.secondary).textCase(nil)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .thunderScreen()
        .safeAreaInset(edge: .bottom) {
            if removable > 0 {
                ThunderPrimaryButton(title: "Review \(ThunderFormat.files(removable)) to Trash", symbol: "trash", destructive: true) {
                    let plan = ThunderDuplicateFinder.cleanupPlan(groups ?? [])
                    path.append(.preview(ThunderPreviewRequest(rules: [], title: "Duplicates", plan: plan)))
                }
                .padding(.horizontal, 18).padding(.vertical, 8)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .center).ignoresSafeArea())
            }
        }
        .onDisappear { stop() }
    }

    private func fileRow(_ g: ThunderDuplicateGroup, _ f: ThunderFileFacts) -> some View {
        let keep = g.keep == f.url
        return Button {
            guard var all = groups, let i = all.firstIndex(where: { $0.id == g.id }) else { return }
            all[i].keep = f.url
            groups = all
        } label: {
            HStack(spacing: 12) {
                OrbitCheck(on: keep)
                VStack(alignment: .leading, spacing: 2) {
                    Text(f.name).font(.subheadline.weight(.semibold)).foregroundColor(.white).lineLimit(1).truncationMode(.middle)
                    Text(location(f)).font(.caption).foregroundColor(LibraryTheme.secondary).lineLimit(1).truncationMode(.head)
                }
                Spacer(minLength: 0)
                ThunderBadge(text: keep ? "KEEP" : (g.keep == nil ? "CHOOSE" : "TRASH"),
                             color: keep ? ThunderTokens.success : (g.keep == nil ? ThunderTokens.warning : LibraryTheme.danger))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(LibraryTheme.card)
        .accessibilityLabel("\(f.name), \(keep ? "kept" : "will be trashed")")
        .accessibilityHint("Keep this copy")
    }

    private func location(_ f: ThunderFileFacts) -> String {
        let parent = f.url.deletingLastPathComponent()
        let docs = ThunderPaths.documents.standardizedFileURL.path
        let p = parent.standardizedFileURL.path
        let rel = p.hasPrefix(docs) ? "Library" + p.dropFirst(docs.count) : parent.lastPathComponent
        let date = f.modified.map { " · " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""
        return rel + date
    }

    private func reapply(_ s: ThunderKeepStrategy) {
        guard var all = groups else { return }
        for i in all.indices { all[i].keep = ThunderDuplicateFinder.keeper(all[i].files, s) }
        groups = all
    }

    private func scan() {
        scanning = true
        let box = status
        let roots = roots
        let strategy = strategy
        task = Task {
            do {
                let found = try await model.engine.findDuplicates(in: roots, strategy: strategy) { p in
                    Task { @MainActor in box.update(p) }
                }
                if !Task.isCancelled { groups = found }
            } catch is CancellationError {
            } catch {
                model.show(error)
            }
            scanning = false
        }
    }

    private func stop() {
        task?.cancel()
        task = nil
        scanning = false
    }
}

@MainActor
@Observable
final class ThunderDuplicateStatus {
    var text = "Scanning"

    func update(_ p: ThunderDuplicateProgress) {
        switch p.stage {
        case .scanning:    text = "\(ThunderFormat.files(p.done)) found"
        case .partialHash: text = "Comparing \(p.done)/\(p.total)"
        case .fullHash:    text = "Verifying \(p.done)/\(p.total)"
        case .done:        text = "Done"
        }
    }
}
