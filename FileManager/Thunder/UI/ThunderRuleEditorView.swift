//
//  ThunderRuleEditorView.swift
//  Rule editor: name, folders, trigger, a visual condition builder (All / Any / None groups,
//  nested once), ordered actions with drag-reorder, conflict policy, and a live
//  "N files match" count (debounced, cancelled when the rule changes again).
//

import SwiftUI

// MARK: - Editable drafts (stable ids for ForEach bindings)

struct ThunderConditionDraft: Identifiable, Hashable {
    var id = UUID()
    var isGroup: Bool
    var matchAll = true
    var negate = false
    var children: [ThunderConditionDraft] = []
    var leaf: ThunderCondition = .always

    static func group(all: Bool, _ children: [ThunderConditionDraft] = []) -> ThunderConditionDraft {
        ThunderConditionDraft(isGroup: true, matchAll: all, children: children)
    }

    static func leaf(_ c: ThunderCondition) -> ThunderConditionDraft {
        ThunderConditionDraft(isGroup: false, leaf: c)
    }

    static func from(_ c: ThunderCondition) -> ThunderConditionDraft {
        switch c {
        case .always:          return .group(all: true)
        case .all(let list):   return .group(all: true, list.map { from($0) })
        case .any(let list):   return .group(all: false, list.map { from($0) })
        case .not(let inner):
            var d = from(inner)
            d.negate.toggle()
            return d
        default:               return .leaf(c)
        }
    }

    var condition: ThunderCondition {
        let base: ThunderCondition
        if isGroup {
            let list = children.map(\.condition)
            if list.isEmpty { base = .always }
            else if list.count == 1 && !negate { base = list[0] }
            else { base = matchAll ? .all(list) : .any(list) }
        } else {
            base = leaf
        }
        return negate ? .not(base) : base
    }
}

struct ThunderActionDraft: Identifiable, Hashable {
    var id = UUID()
    var action: ThunderAction
}

// MARK: - Catalogs

enum ThunderConditionCatalog {
    static let leaves: [(title: String, symbol: String, make: ThunderCondition)] = [
        ("Kind", "square.grid.2x2", .category(.images)),
        ("File Type", "doc.badge.gearshape", .conformsTo("public.image")),
        ("Extension", "textformat", .ext(["jpg"])),
        ("Name", "character.cursor.ibeam", .name(ThunderTextMatch(.contains, ""))),
        ("Size", "scalemass", .size(.gt, 100 * 1_048_576)),
        ("Date", "calendar", .date(.modified, .lt, Date())),
        ("Age", "hourglass", .age(.modified, .gt, 30)),
        ("Path", "arrow.triangle.branch", .path(ThunderTextMatch(.contains, ""))),
        ("Parent Folder", "folder", .parent(ThunderTextMatch(.equals, ""))),
        ("Tag", "tag", .hasTag("")),
        ("Photo Date", "camera", .exifDate(.lt, Date())),
        ("Camera", "camera.aperture", .exifCamera(ThunderTextMatch(.contains, "iPhone"))),
        ("Has Location", "location", .exifHasGPS(true)),
        ("Audio Tag", "music.mic", .audio(.artist, ThunderTextMatch(.contains, ""))),
        ("Video Length", "timer", .videoDuration(.gt, 600)),
        ("Video Resolution", "4k.tv", .videoHeight(.ge, 1080)),
        ("Is Duplicate", "square.on.square", .isDuplicate)
    ]

    static func title(_ c: ThunderCondition) -> (String, String) {
        switch c {
        case .category:      return ("Kind", "square.grid.2x2")
        case .conformsTo:    return ("File Type", "doc.badge.gearshape")
        case .ext:           return ("Extension", "textformat")
        case .name:          return ("Name", "character.cursor.ibeam")
        case .size:          return ("Size", "scalemass")
        case .date:          return ("Date", "calendar")
        case .age:           return ("Age", "hourglass")
        case .path:          return ("Path", "arrow.triangle.branch")
        case .parent:        return ("Parent Folder", "folder")
        case .hasTag:        return ("Tag", "tag")
        case .exifDate:      return ("Photo Date", "camera")
        case .exifCamera:    return ("Camera", "camera.aperture")
        case .exifHasGPS:    return ("Has Location", "location")
        case .audio:         return ("Audio Tag", "music.mic")
        case .videoDuration: return ("Video Length", "timer")
        case .videoHeight:   return ("Video Resolution", "4k.tv")
        case .isDuplicate:   return ("Is Duplicate", "square.on.square")
        case .always, .all, .any, .not: return ("Group", "square.stack")
        }
    }

    static let actions: [ThunderAction] = [
        .move(to: "{kind}"), .rename("{date:yyyy-MM-dd} {name}"), .copy(to: "~/Backup"),
        .moveBesideMatch(extensions: ["mkv", "mp4"]), .tag(add: ["Thunder"], remove: []),
        .createFolder("Archive"), .setDates(.exifToBoth), .extract(to: nil, trashArchive: false), .trash
    ]

    static let types: [(String, String)] = [
        ("Image", "public.image"), ("Movie", "public.movie"), ("Audio", "public.audio"),
        ("PDF", "com.adobe.pdf"), ("Text", "public.text"), ("Archive", "public.archive"),
        ("Source Code", "public.source-code"), ("Spreadsheet", "public.spreadsheet")
    ]
}

private enum TriggerKind: String, CaseIterable {
    case manual, onImport, folderWatch, scheduled
    var title: String {
        switch self {
        case .manual: return "Manual"
        case .onImport: return "On Import"
        case .folderWatch: return "When Folder Changes"
        case .scheduled: return "On a Schedule"
        }
    }
}

private struct LiveKey: Hashable {
    let condition: ThunderCondition
    let scopes: [ThunderScopeRef]
    let recursive: Bool
}

// MARK: - Editor

struct ThunderRuleEditorView: View {
    let isNew: Bool
    let context: ThunderContext
    @Binding var path: [ThunderRoute]

    @Environment(\.dismiss) private var dismiss
    @State private var model = ThunderModel.shared
    @State private var rule: ThunderRule
    @State private var root: ThunderConditionDraft
    @State private var actions: [ThunderActionDraft]
    @State private var expanded: UUID?
    @State private var matched: (Int, Int)?
    @State private var counting = false
    @State private var confirmDelete = false
    @State private var confirmDiscard = false
    @State private var editMode: EditMode = .inactive
    private let original: ThunderRule

    init(rule: ThunderRule, isNew: Bool, context: ThunderContext, path: Binding<[ThunderRoute]>) {
        self.isNew = isNew
        self.context = context
        self._path = path
        self.original = rule
        _rule = State(initialValue: rule)
        var r = ThunderConditionDraft.from(rule.condition)
        if !r.isGroup { r = .group(all: true, [r]) }
        _root = State(initialValue: r)
        _actions = State(initialValue: rule.actions.map { ThunderActionDraft(action: $0) })
    }

    private var built: ThunderRule {
        var r = rule
        r.condition = root.condition
        r.actions = actions.map(\.action)
        return r
    }

    private var dirty: Bool { isNew || built != original }

    private var problems: [String] {
        var out: [String] = []
        if rule.name.trimmingCharacters(in: .whitespaces).isEmpty { out.append("Give the rule a name.") }
        if actions.isEmpty { out.append("Add at least one action.") }
        if rule.scopes.isEmpty { out.append("Pick at least one folder.") }
        for a in actions {
            for t in a.action.templates where !ThunderTemplate(t).isValid {
                out.append("“\(t)” isn't a valid template.")
            }
        }
        if !Self.regexesValid(root.condition) { out.append("A regular expression is invalid.") }
        return out
    }

    private static func regexesValid(_ c: ThunderCondition) -> Bool {
        switch c {
        case .all(let l), .any(let l): return l.allSatisfy(regexesValid)
        case .not(let i): return regexesValid(i)
        case .name(let m), .path(let m), .parent(let m), .exifCamera(let m), .audio(_, let m):
            return m.mode != .regex || ThunderMatcher.isValidRegex(m.pattern)
        default: return true
        }
    }

    var body: some View {
        List {
            Section { basics } header: { header("Rule") }
            Section { scopes } header: { header("Folders") } footer: {
                Text("“~/” in a destination starts at the Library root; anything else is relative to the folder above.")
            }
            Section { trigger } header: { header("When") } footer: {
                Text("Automatic triggers only run a rule after you've previewed and run it once.")
            }
            Section { conditionsEditor } header: { header("If a file matches") } footer: { liveCount }
            Section {
                ForEach($actions) { $a in
                    actionRow($a)
                }
                .onMove { actions.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { actions.remove(atOffsets: $0) }
                addActionMenu
            } header: {
                HStack {
                    header("Then")
                    Spacer()
                    if actions.count > 1 {
                        Button(editMode == .active ? "Done" : "Reorder") {
                            withAnimation { editMode = editMode == .active ? .inactive : .active }
                        }
                        .font(.footnote.weight(.semibold)).foregroundColor(LibraryTheme.accent).textCase(nil)
                    }
                }
            } footer: { Text("Actions run in order. Drag to reorder.") }
            Section { conflictSection } header: { header("If the name is taken") }
            if !problems.isEmpty {
                Section {
                    ForEach(problems, id: \.self) {
                        Label($0, systemImage: "exclamationmark.circle").font(.footnote).foregroundColor(ThunderTokens.warning)
                    }
                }
            }
            Section {
                Button { previewNow() } label: {
                    Label(rule.hasRunOnce ? "Save & Preview" : "Save & Preview (first run is a dry run)", systemImage: "eye")
                        .font(.body.weight(.semibold))
                }
                .disabled(!problems.isEmpty)
                if !isNew {
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete Rule", systemImage: "trash") }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .environment(\.editMode, $editMode)
        .thunderScreen(isNew ? "New Rule" : "Edit Rule")
        .navigationBarBackButtonHidden(dirty)
        .toolbar {
            if dirty {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { if isNew || built != original { confirmDiscard = true } else { dismiss() } }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Save") { Task { await model.save(built); dismiss() } }
                    .fontWeight(.semibold).disabled(!problems.isEmpty)
            }
        }
        .task(id: LiveKey(condition: root.condition, scopes: rule.scopes, recursive: rule.recursive)) { await count() }
        .confirmationDialog("Discard changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) { dismiss() }
        }
        .confirmationDialog("Delete “\(rule.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Rule", role: .destructive) { Task { await model.delete([rule.id]); dismiss() } }
        } message: { Text("Files aren't touched. Past runs stay in History.") }
    }

    private func header(_ s: String) -> some View {
        Text(s.uppercased()).font(.footnote.weight(.semibold)).tracking(1.2).foregroundColor(LibraryTheme.secondary)
    }

    private func previewNow() {
        let r = built
        Task {
            await model.save(r)
            path.append(.preview(ThunderPreviewRequest(rules: [r], title: r.name)))
        }
    }

    // MARK: Live count

    private func count() async {
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }
        counting = true
        defer { counting = false }
        var probe = built
        probe.enabled = true
        do {
            let r = try await model.engine.matchCount(probe, context: context)
            if !Task.isCancelled { matched = (r.matched, r.scanned) }
        } catch {
            if !Task.isCancelled { matched = nil }
        }
    }

    @ViewBuilder
    private var liveCount: some View {
        HStack(spacing: 6) {
            if counting { ProgressView().controlSize(.mini) }
            if let pair = matched {
                Text("\(pair.0) of \(ThunderFormat.files(pair.1)) match")
                    .foregroundColor(pair.0 > 0 ? LibraryTheme.accentSoft : LibraryTheme.secondary)
            } else if !counting {
                Text("Folders unavailable").foregroundColor(LibraryTheme.secondary)
            }
        }
        .font(.footnote.weight(.semibold))
        .accessibilityElement(children: .combine)
    }

    // MARK: Basics

    @ViewBuilder
    private var basics: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(["bolt.fill", "photo.on.rectangle.angled", "film", "music.note.list", "doc.richtext",
                         "arrow.down.circle", "archivebox", "tag", "folder", "camera.viewfinder", "captions.bubble",
                         "chevron.left.forwardslash.chevron.right"], id: \.self) { s in
                    Button { rule.symbol = s } label: { Label(s, systemImage: s) }
                }
            } label: { ThunderIconTile(symbol: rule.symbol, tint: LibraryTheme.accentSoft, side: 40) }
            .accessibilityLabel("Rule icon")
            TextField("Rule name", text: $rule.name)
                .font(.body.weight(.semibold))
                .submitLabel(.done)
        }
        .listRowBackground(LibraryTheme.card)
        Toggle("Enabled", isOn: $rule.enabled).listRowBackground(LibraryTheme.card)
    }

    // MARK: Scopes

    @ViewBuilder
    private var scopes: some View {
        ForEach(Array(rule.scopes.enumerated()), id: \.offset) { i, s in
            HStack {
                Label(scopeTitle(s), systemImage: scopeSymbol(s)).lineLimit(1)
                Spacer()
                if rule.scopes.count > 1 {
                    Button { rule.scopes.remove(at: i) } label: { Image(systemName: "minus.circle.fill").foregroundColor(LibraryTheme.danger) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(scopeTitle(s))")
                }
            }
            .listRowBackground(LibraryTheme.card)
        }
        Menu {
            Button { add(.context) } label: { Label("Folder Thunder is opened from", systemImage: "scope") }
            Button { add(ThunderScopes.reference(for: context.folder)) } label: {
                Label("This folder (\(ThunderFormat.folderTitle(context.folder)))", systemImage: "folder")
            }
            Button { add(.library("")) } label: { Label("Whole Library", systemImage: "internaldrive") }
            let mounts = LibraryMounts.shared.mountedURLs()
            if !mounts.isEmpty {
                Section("Mounted Folders") {
                    ForEach(mounts, id: \.self) { m in
                        Button { add(.mounted(root: m.path, sub: "")) } label: {
                            Label(m.lastPathComponent, systemImage: "externaldrive.connected.to.line.below")
                        }
                    }
                }
            }
        } label: { Label("Add Folder", systemImage: "plus") }
        .listRowBackground(LibraryTheme.card)
        Toggle("Include subfolders", isOn: $rule.recursive).listRowBackground(LibraryTheme.card)
    }

    private func add(_ s: ThunderScopeRef) {
        if !rule.scopes.contains(s) { rule.scopes.append(s) }
    }

    private func scopeTitle(_ s: ThunderScopeRef) -> String {
        if case .context = s { return "Current folder (\(ThunderFormat.folderTitle(context.folder)))" }
        return s.title
    }

    private func scopeSymbol(_ s: ThunderScopeRef) -> String {
        switch s {
        case .context: return "scope"
        case .library(let rel): return rel.isEmpty ? "internaldrive" : "folder"
        case .mounted: return "externaldrive.connected.to.line.below"
        }
    }

    // MARK: Trigger

    @ViewBuilder
    private var trigger: some View {
        let kind = Binding<TriggerKind>(
            get: {
                switch rule.trigger {
                case .manual: return .manual
                case .onImport: return .onImport
                case .folderWatch: return .folderWatch
                case .scheduled: return .scheduled
                }
            },
            set: { k in
                switch k {
                case .manual: rule.trigger = .manual
                case .onImport: rule.trigger = .onImport
                case .folderWatch: rule.trigger = .folderWatch
                case .scheduled: rule.trigger = .scheduled(hours: 24)
                }
            })
        Picker("Run", selection: kind) {
            ForEach(TriggerKind.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .listRowBackground(LibraryTheme.card)
        if case .scheduled(let h) = rule.trigger {
            Stepper(value: Binding(get: { h }, set: { rule.trigger = .scheduled(hours: max(1, $0)) }),
                    in: 1...(24 * 30), step: h >= 24 ? 24 : 1) {
                Text(h % 24 == 0 ? "Every \(h / 24) day\(h == 24 ? "" : "s")" : "Every \(h) hour\(h == 1 ? "" : "s")")
            }
            .listRowBackground(LibraryTheme.card)
        }
    }

    // MARK: Conditions

    private var conditionsEditor: some View {
        ThunderConditionNodeView(node: $root, depth: 0, onDelete: nil)
            .listRowBackground(LibraryTheme.card)
            .listRowInsets(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
    }

    // MARK: Actions

    private func actionRow(_ a: Binding<ThunderActionDraft>) -> some View {
        let open = expanded == a.wrappedValue.id
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.smooth(duration: 0.25)) { expanded = open ? nil : a.wrappedValue.id }
            } label: {
                HStack(spacing: 12) {
                    ThunderIconTile(symbol: a.wrappedValue.action.symbol,
                                    tint: a.wrappedValue.action.isDestructive ? LibraryTheme.danger : LibraryTheme.accentSoft,
                                    side: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.wrappedValue.action.title).font(.body.weight(.semibold)).foregroundColor(.white)
                        Text(actionSummary(a.wrappedValue.action)).font(.footnote).foregroundColor(LibraryTheme.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.footnote.weight(.semibold)).foregroundColor(LibraryTheme.chevron)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(open ? "Collapse" : "Edit this action")
            if open { ThunderActionEditor(action: a.action) }
        }
        .padding(.vertical, 4)
        .listRowBackground(LibraryTheme.card)
    }

    private func actionSummary(_ a: ThunderAction) -> String {
        switch a {
        case .move(let t):            return "to \(t)"
        case .copy(let t):            return "to \(t)"
        case .rename(let t):          return t
        case .moveBesideMatch(let e): return "next to " + e.map { "." + $0 }.joined(separator: ", ")
        case .tag(let add, let rem):  return (add.map { "+\($0)" } + rem.map { "−\($0)" }).joined(separator: " ")
        case .trash:                  return "Restorable from Trash for 30 days"
        case .extract(let t, let tr): return (t.map { "into \($0)" } ?? "next to the archive") + (tr ? ", then trash archive" : "")
        case .createFolder(let t):    return t
        case .setDates(let s):        return s.title
        }
    }

    private var addActionMenu: some View {
        Menu {
            ForEach(Array(ThunderConditionCatalog.actions.enumerated()), id: \.offset) { _, a in
                Button {
                    let d = ThunderActionDraft(action: a)
                    actions.append(d)
                    expanded = d.id
                } label: { Label(a.title, systemImage: a.symbol) }
            }
        } label: { Label("Add Action", systemImage: "plus") }
        .listRowBackground(LibraryTheme.card)
    }

    // MARK: Conflicts

    @ViewBuilder
    private var conflictSection: some View {
        Picker("Policy", selection: $rule.conflict) {
            ForEach(ThunderConflictPolicy.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .listRowBackground(LibraryTheme.card)
        Toggle("Lowercase extensions", isOn: $rule.lowercaseExtensions).listRowBackground(LibraryTheme.card)
    }
}

// MARK: - Condition tree

struct ThunderConditionNodeView: View {
    @Binding var node: ThunderConditionDraft
    let depth: Int
    let onDelete: (() -> Void)?

    private enum GroupMode: String, CaseIterable { case all, any, noneOf
        var title: String { self == .all ? "All of" : self == .any ? "Any of" : "None of" }
    }

    var body: some View {
        if node.isGroup { group } else { leafRow }
    }

    private var mode: Binding<GroupMode> {
        Binding(get: { node.negate ? .noneOf : (node.matchAll ? .all : .any) },
                set: { m in
                    switch m {
                    case .all:  node.matchAll = true;  node.negate = false
                    case .any:  node.matchAll = false; node.negate = false
                    case .noneOf: node.matchAll = false; node.negate = true
                    }
                })
    }

    private var group: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Picker("Match", selection: mode) {
                    ForEach(GroupMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(LibraryTheme.accentSoft)
                Text(depth == 0 ? "these conditions" : "these")
                    .font(.subheadline).foregroundColor(LibraryTheme.secondary)
                Spacer(minLength: 0)
                if let onDelete {
                    Button(action: onDelete) { Image(systemName: "trash").foregroundColor(LibraryTheme.danger) }
                        .buttonStyle(.plain).accessibilityLabel("Remove group")
                }
            }
            if node.children.isEmpty {
                Text("No conditions: every file matches.").font(.footnote).foregroundColor(LibraryTheme.secondary)
            }
            ForEach($node.children) { $child in
                let id = child.id
                ThunderConditionNodeView(node: $child, depth: depth + 1) {
                    withAnimation(.smooth(duration: 0.2)) { node.children.removeAll { $0.id == id } }
                }
                .padding(.leading, depth == 0 ? 0 : 10)
            }
            Menu {
                ForEach(Array(ThunderConditionCatalog.leaves.enumerated()), id: \.offset) { _, leaf in
                    Button { node.children.append(.leaf(leaf.make)) } label: { Label(leaf.title, systemImage: leaf.symbol) }
                }
                if depth == 0 {
                    Divider()
                    Button { node.children.append(.group(all: false)) } label: {
                        Label("Group (Any of…)", systemImage: "square.stack")
                    }
                }
            } label: {
                Label(depth == 0 ? "Add Condition" : "Add", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold)).foregroundColor(LibraryTheme.accent)
            }
        }
        .padding(depth == 0 ? 0 : 10)
        .background {
            if depth > 0 {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.04))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Orbit.hairline))
            }
        }
    }

    private var leafRow: some View {
        let (title, symbol) = ThunderConditionCatalog.title(node.leaf)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundColor(LibraryTheme.accentSoft).frame(width: 20)
                Text(title).font(.subheadline.weight(.semibold)).foregroundColor(.white)
                Spacer(minLength: 0)
                Button { node.negate.toggle() } label: {
                    Text("NOT").font(.caption2.weight(.heavy))
                        .foregroundColor(node.negate ? .white : LibraryTheme.secondary)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(Capsule().fill(node.negate ? LibraryTheme.danger : Color.white.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(node.negate ? "Negated, tap to match normally" : "Negate this condition")
                if let onDelete {
                    Button(action: onDelete) { Image(systemName: "minus.circle.fill").foregroundColor(LibraryTheme.danger) }
                        .buttonStyle(.plain).accessibilityLabel("Remove \(title)")
                }
            }
            ThunderLeafEditor(condition: $node.leaf)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.04)))
    }
}

// MARK: - Leaf editor

struct ThunderLeafEditor: View {
    @Binding var condition: ThunderCondition

    var body: some View {
        switch condition {
        case .category(let k):
            Picker("Kind", selection: Binding(get: { k }, set: { condition = .category($0) })) {
                ForEach(ThunderKind.allCases, id: \.self) { Text($0.folderName).tag($0) }
            }
            .pickerStyle(.menu)
        case .conformsTo(let id):
            Picker("Type", selection: Binding(get: { id }, set: { condition = .conformsTo($0) })) {
                ForEach(ThunderConditionCatalog.types, id: \.1) { Text($0.0).tag($0.1) }
                if !ThunderConditionCatalog.types.contains(where: { $0.1 == id }) { Text(id).tag(id) }
            }
            .pickerStyle(.menu)
        case .ext(let list):
            ThunderListField(placeholder: "jpg, png, heic", values: Binding(get: { list }, set: { condition = .ext($0) }))
        case .name(let m):
            ThunderTextMatchEditor(match: Binding(get: { m }, set: { condition = .name($0) }))
        case .path(let m):
            ThunderTextMatchEditor(match: Binding(get: { m }, set: { condition = .path($0) }))
        case .parent(let m):
            ThunderTextMatchEditor(match: Binding(get: { m }, set: { condition = .parent($0) }))
        case .exifCamera(let m):
            ThunderTextMatchEditor(match: Binding(get: { m }, set: { condition = .exifCamera($0) }))
        case .size(let op, let bytes):
            HStack {
                ThunderComparePicker(value: Binding(get: { op }, set: { condition = .size($0, bytes) }))
                TextField("MB", value: Binding(get: { Double(bytes) / 1_048_576 },
                                               set: { condition = .size(op, Int64(max(0, $0) * 1_048_576)) }),
                          format: .number.precision(.fractionLength(0...2)))
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                Text("MB").foregroundColor(LibraryTheme.secondary)
            }
        case .date(let field, let op, let d):
            HStack {
                ThunderDateFieldPicker(value: Binding(get: { field }, set: { condition = .date($0, op, d) }))
                ThunderComparePicker(value: Binding(get: { op }, set: { condition = .date(field, $0, d) }))
                DatePicker("", selection: Binding(get: { d }, set: { condition = .date(field, op, $0) }), displayedComponents: .date)
                    .labelsHidden()
            }
        case .age(let field, let op, let days):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    ThunderDateFieldPicker(value: Binding(get: { field }, set: { condition = .age($0, op, days) }))
                    Picker("", selection: Binding(get: { op == .lt || op == .le ? 0 : 1 },
                                                  set: { condition = .age(field, $0 == 0 ? .lt : .gt, days) })) {
                        Text("less than").tag(0)
                        Text("more than").tag(1)
                    }
                    .pickerStyle(.menu).labelsHidden()
                }
                Stepper(value: Binding(get: { days }, set: { condition = .age(field, op, max(0, $0)) }), in: 0...3650) {
                    Text("\(days) day\(days == 1 ? "" : "s") ago")
                }
            }
        case .hasTag(let t):
            TextField("Tag name", text: Binding(get: { t }, set: { condition = .hasTag($0) }))
        case .exifDate(let op, let d):
            HStack {
                ThunderComparePicker(value: Binding(get: { op }, set: { condition = .exifDate($0, d) }))
                DatePicker("", selection: Binding(get: { d }, set: { condition = .exifDate(op, $0) }), displayedComponents: .date)
                    .labelsHidden()
            }
        case .exifHasGPS(let on):
            Toggle("Has location", isOn: Binding(get: { on }, set: { condition = .exifHasGPS($0) }))
        case .audio(let field, let m):
            VStack(alignment: .leading, spacing: 6) {
                Picker("Field", selection: Binding(get: { field }, set: { condition = .audio($0, m) })) {
                    Text("Artist").tag(ThunderAudioField.artist)
                    Text("Album").tag(ThunderAudioField.album)
                    Text("Year").tag(ThunderAudioField.year)
                }
                .pickerStyle(.segmented)
                ThunderTextMatchEditor(match: Binding(get: { m }, set: { condition = .audio(field, $0) }))
            }
        case .videoDuration(let op, let s):
            HStack {
                ThunderComparePicker(value: Binding(get: { op }, set: { condition = .videoDuration($0, s) }))
                Stepper(value: Binding(get: { Int(s / 60) }, set: { condition = .videoDuration(op, Double(max(0, $0)) * 60) }),
                        in: 0...600) {
                    Text("\(Int(s / 60)) min")
                }
            }
        case .videoHeight(let op, let h):
            HStack {
                ThunderComparePicker(value: Binding(get: { op }, set: { condition = .videoHeight($0, h) }))
                Picker("", selection: Binding(get: { h }, set: { condition = .videoHeight(op, $0) })) {
                    ForEach([480, 720, 1080, 1440, 2160], id: \.self) { Text("\($0)p").tag($0) }
                }
                .pickerStyle(.menu).labelsHidden()
            }
        case .isDuplicate:
            Text("Matches every copy except the oldest one.").font(.footnote).foregroundColor(LibraryTheme.secondary)
        case .always, .all, .any, .not:
            EmptyView()
        }
    }
}

struct ThunderComparePicker: View {
    @Binding var value: ThunderCompare
    var body: some View {
        Picker("", selection: $value) {
            ForEach(ThunderCompare.allCases, id: \.self) { Text($0.symbol).tag($0) }
        }
        .pickerStyle(.menu).labelsHidden().fixedSize()
        .accessibilityLabel("Comparison")
    }
}

struct ThunderDateFieldPicker: View {
    @Binding var value: ThunderDateField
    var body: some View {
        Picker("", selection: $value) {
            ForEach(ThunderDateField.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.menu).labelsHidden().fixedSize()
        .accessibilityLabel("Date")
    }
}

struct ThunderTextMatchEditor: View {
    @Binding var match: ThunderTextMatch

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Picker("", selection: $match.mode) {
                    ForEach(ThunderTextMatch.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu).labelsHidden().fixedSize()
                TextField(match.mode == .glob ? "IMG_*.png" : "text", text: $match.pattern)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(match.mode == .regex || match.mode == .glob ? .body.monospaced() : .body)
                Button { match.caseSensitive.toggle() } label: {
                    Text("Aa").font(.footnote.weight(.bold))
                        .foregroundColor(match.caseSensitive ? .white : LibraryTheme.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Capsule().fill(match.caseSensitive ? LibraryTheme.accent : Color.white.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(match.caseSensitive ? "Case sensitive" : "Ignores case")
            }
            if match.mode == .regex && !ThunderMatcher.isValidRegex(match.pattern) {
                Text("Invalid regular expression").font(.caption).foregroundColor(LibraryTheme.danger)
            }
        }
    }
}

/// Comma-separated list editor that doesn't fight the cursor while typing.
struct ThunderListField: View {
    let placeholder: String
    @Binding var values: [String]
    @State private var text = ""
    @State private var seeded = false

    var body: some View {
        TextField(placeholder, text: $text)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .onAppear {
                guard !seeded else { return }
                seeded = true
                text = values.joined(separator: ", ")
            }
            .onChange(of: text) { _, t in
                values = t.split(whereSeparator: { $0 == "," || $0 == " " })
                    .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". *")) }
                    .filter { !$0.isEmpty }
            }
    }
}

// MARK: - Action editor

struct ThunderActionEditor: View {
    @Binding var action: ThunderAction

    var body: some View {
        switch action {
        case .move(let t):
            ThunderTemplateField(label: "Destination folder", text: Binding(get: { t }, set: { action = .move(to: $0) }), isFolder: true)
        case .copy(let t):
            ThunderTemplateField(label: "Copy into folder", text: Binding(get: { t }, set: { action = .copy(to: $0) }), isFolder: true)
        case .rename(let t):
            ThunderTemplateField(label: "New name (extension is kept)", text: Binding(get: { t }, set: { action = .rename($0) }), isFolder: false)
        case .createFolder(let t):
            ThunderTemplateField(label: "Folder", text: Binding(get: { t }, set: { action = .createFolder($0) }), isFolder: true)
        case .moveBesideMatch(let exts):
            VStack(alignment: .leading, spacing: 4) {
                Text("Next to a file with the same name and one of:").font(.footnote).foregroundColor(LibraryTheme.secondary)
                ThunderListField(placeholder: "mkv, mp4", values: Binding(get: { exts }, set: { action = .moveBesideMatch(extensions: $0) }))
            }
        case .tag(let add, let remove):
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Add") {
                    ThunderListField(placeholder: "Work, Red", values: Binding(get: { add }, set: { action = .tag(add: $0, remove: remove) }))
                }
                LabeledContent("Remove") {
                    ThunderListField(placeholder: "Inbox", values: Binding(get: { remove }, set: { action = .tag(add: add, remove: $0) }))
                }
            }
        case .trash:
            Label("Moves matching files to the Library Trash. You can undo the run or restore from Trash for 30 days.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.footnote).foregroundColor(ThunderTokens.warning)
        case .extract(let to, let trashArchive):
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Into a specific folder", isOn: Binding(get: { to != nil },
                                                             set: { action = .extract(to: $0 ? "Extracted" : nil, trashArchive: trashArchive) }))
                if let to {
                    ThunderTemplateField(label: "Folder", text: Binding(get: { to }, set: { action = .extract(to: $0, trashArchive: trashArchive) }), isFolder: true)
                }
                Toggle("Move the archive to Trash after", isOn: Binding(get: { trashArchive }, set: { action = .extract(to: to, trashArchive: $0) }))
                Text("Only standard .zip files.").font(.caption).foregroundColor(LibraryTheme.secondary)
            }
        case .setDates(let s):
            Picker("Set", selection: Binding(get: { s }, set: { action = .setDates($0) })) {
                ForEach(ThunderDateSource.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
        }
    }
}

struct ThunderTemplateField: View {
    let label: String
    @Binding var text: String
    let isFolder: Bool
    private let formatters = ThunderFormatterCache()

    var body: some View {
        let tpl = ThunderTemplate(text)
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption.weight(.semibold)).foregroundColor(LibraryTheme.secondary)
            TextField(isFolder ? "Photos/{date:yyyy}" : "{date:yyyy-MM-dd} {name}", text: $text)
                .font(.body.monospaced())
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(ThunderTemplate.tokens, id: \.name) { t in
                        Button { text += t.name == "date" ? "{date:yyyy-MM}" : t.name == "counter" ? "{counter:3}" : "{\(t.name)}" } label: {
                            Text("{\(t.name)}").font(.caption.monospaced().weight(.semibold))
                                .foregroundColor(LibraryTheme.accentSoft)
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(Capsule().fill(LibraryTheme.accent.opacity(0.14)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Insert \(t.name): \(t.help)")
                    }
                }
            }
            if tpl.isValid {
                Text("e.g. \(tpl.preview(formatters: formatters))\(isFolder ? "/" : ".HEIC")")
                    .font(.caption.monospaced()).foregroundColor(LibraryTheme.secondary).lineLimit(1).truncationMode(.middle)
            } else {
                Text("Check the braces and token names.").font(.caption).foregroundColor(LibraryTheme.danger)
            }
        }
    }
}
