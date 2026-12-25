//
//  ThunderIntents.swift
//  Shortcuts / Siri: Run Thunder Rule, Organize Folder, Find Duplicates. No entitlement needed.
//  Rules still need one confirmed (previewed) run in the app before Shortcuts may run them.
//
//  If the app already has an AppShortcutsProvider, move the three AppShortcut entries below into
//  it and delete ThunderShortcuts (an app may have only one provider).
//

import AppIntents
import Foundation

nonisolated struct ThunderRuleEntity: AppEntity, Identifiable, Sendable {
    let id: UUID
    let name: String
    let symbol: String

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Thunder Rule" }
    static var defaultQuery: ThunderRuleQuery { ThunderRuleQuery() }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", image: .init(systemName: symbol))
    }

    init(_ rule: ThunderRule) {
        id = rule.id
        name = rule.name
        symbol = rule.symbol
    }
}

nonisolated struct ThunderRuleQuery: EntityQuery, Sendable {
    init() {}

    func entities(for identifiers: [UUID]) async throws -> [ThunderRuleEntity] {
        await ThunderStore.shared.rules().filter { identifiers.contains($0.id) }.map(ThunderRuleEntity.init)
    }

    func suggestedEntities() async throws -> [ThunderRuleEntity] {
        await ThunderStore.shared.rules().filter(\.enabled).map(ThunderRuleEntity.init)
    }
}

nonisolated enum ThunderIntentSupport {
    static func summary(_ r: ThunderRunResult?) -> String {
        guard let r else { return "Everything is already organized." }
        var parts = ["\(r.succeeded) change\(r.succeeded == 1 ? "" : "s")"]
        if r.failed > 0 { parts.append("\(r.failed) failed") }
        if r.skipped > 0 { parts.append("\(r.skipped) skipped") }
        return parts.joined(separator: ", ") + ". Undo it from Thunder ▸ History."
    }

    /// "", "Downloads" or "Movies/2024" → a folder inside the Library.
    static func folder(_ path: String?) throws -> URL {
        let raw = (path ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let url = raw.isEmpty ? ThunderPaths.documents
                              : ThunderPaths.documents.appendingPathComponent(raw, isDirectory: true)
        try ThunderScopeGuard.current().check(url)
        guard ThunderScopes.reachable(url) else { throw ThunderError.scopeUnavailable(url.path) }
        return url
    }

    static func ready(_ rules: [ThunderRule]) async throws -> [ThunderRule] {
        let settings = await ThunderStore.shared.settings()
        let ok = rules.filter { $0.enabled && $0.hasRunOnce && !(settings.confirmDestructive && $0.hasDestructiveAction) }
        guard !ok.isEmpty else {
            throw ThunderError.needsFirstRun(rules.first?.name ?? "Thunder")
        }
        return ok
    }
}

nonisolated struct RunThunderRuleIntent: AppIntent {
    static var title: LocalizedStringResource { "Run Thunder Rule" }
    static var description: IntentDescription {
        IntentDescription("Runs a Thunder rule that you have previewed and run once in the app.")
    }

    @Parameter(title: "Rule") var rule: ThunderRuleEntity

    static var parameterSummary: some ParameterSummary { Summary("Run \(\.$rule)") }

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let r = await ThunderStore.shared.rule(rule.id) else { throw ThunderError.ruleNotFound(rule.name) }
        let rules = try await ThunderIntentSupport.ready([r])
        let result = try await ThunderEngine.shared.runNow(rules, context: .library())
        return .result(dialog: "\(ThunderIntentSupport.summary(result))")
    }
}

nonisolated struct OrganizeFolderIntent: AppIntent {
    static var title: LocalizedStringResource { "Organize Folder with Thunder" }
    static var description: IntentDescription {
        IntentDescription("Runs every enabled Thunder rule that has run once on a Library folder.")
    }

    @Parameter(title: "Folder", description: "Path inside the Library, e.g. Downloads. Empty = Library.")
    var folder: String?

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let dir = try ThunderIntentSupport.folder(folder)
        let rules = try await ThunderIntentSupport.ready(await ThunderStore.shared.rules())
        let result = try await ThunderEngine.shared.runNow(rules, context: ThunderContext(folder: dir))
        return .result(dialog: "\(ThunderIntentSupport.summary(result))")
    }
}

nonisolated struct FindDuplicatesIntent: AppIntent {
    static var title: LocalizedStringResource { "Find Duplicates with Thunder" }
    static var description: IntentDescription {
        IntentDescription("Counts identical files in a Library folder. Nothing is deleted.")
    }

    @Parameter(title: "Folder", description: "Path inside the Library. Empty = Library.")
    var folder: String?

    init() {}

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let dir = try ThunderIntentSupport.folder(folder)
        let groups = try await ThunderEngine.shared.findDuplicates(in: [dir], strategy: .oldest)
        let extra = groups.reduce(0) { $0 + $1.files.count - 1 }
        let bytes = groups.reduce(Int64(0)) { $0 + $1.wasted }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        let text = extra == 0 ? "No duplicates found."
                              : "\(extra) duplicate file\(extra == 1 ? "" : "s") using \(size). Clean them up in Thunder ▸ Duplicates."
        return .result(value: extra, dialog: "\(text)")
    }
}

nonisolated struct ThunderShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RunThunderRuleIntent(),
                    phrases: ["Run \(\.$rule) in \(.applicationName)", "Thunder \(\.$rule) in \(.applicationName)"],
                    shortTitle: "Run Thunder Rule", systemImageName: "bolt.fill")
        AppShortcut(intent: OrganizeFolderIntent(),
                    phrases: ["Organize my files with \(.applicationName)"],
                    shortTitle: "Organize Folder", systemImageName: "folder.badge.gearshape")
        AppShortcut(intent: FindDuplicatesIntent(),
                    phrases: ["Find duplicates in \(.applicationName)"],
                    shortTitle: "Find Duplicates", systemImageName: "square.on.square")
        // Drop (DropTransfer.swift): clipboard → paired PC / Mac
        AppShortcut(intent: SendClipboardToPCIntent(),
                    phrases: ["Send clipboard to PC with \(.applicationName)", "Send my clipboard with \(.applicationName)"],
                    shortTitle: "Send Clipboard to PC", systemImageName: "doc.on.clipboard")
        AppShortcut(intent: WakePCIntent(),
                    phrases: ["Wake my PC with \(.applicationName)", "Turn on my PC with \(.applicationName)"],
                    shortTitle: "Wake PC", systemImageName: "bolt.fill")
        AppShortcut(intent: PCPowerIntent(),
                    phrases: ["Control my PC with \(.applicationName)"],
                    shortTitle: "PC Power", systemImageName: "power")
        // Car (CarIntents.swift)
        AppShortcut(intent: CarGoIntent(),
                    phrases: ["Take me \(\.$place) with \(.applicationName)", "Take me \(\.$place) in the car with \(.applicationName)"],
                    shortTitle: "Navigate in the Car", systemImageName: "car.fill")
        AppShortcut(intent: CarPlayListIntent(),
                    phrases: ["Play \(\.$list) in the car with \(.applicationName)", "Play my \(\.$list) list in the car with \(.applicationName)"],
                    shortTitle: "Play in the Car", systemImageName: "music.note.list")
        AppShortcut(intent: CarParkedIntent(),
                    phrases: ["Where did I park with \(.applicationName)", "Find my car with \(.applicationName)"],
                    shortTitle: "Where I Parked", systemImageName: "parkingsign.circle")
    }
}
