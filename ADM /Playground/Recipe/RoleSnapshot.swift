//
//  RoleSnapshot.swift
//  Grim
//
//  Created by rs on 24/10/2026.
//


//
//  RecipeRegression.swift
//  Addon Playground — Stage 5.5 (reconstructed)
//
//  Runs every role of a recipe and compares the output's *shape* with a stored golden
//  snapshot: which values/fields exist and roughly how many items came back.
//

import Foundation

// MARK: - Snapshot

struct RoleSnapshot: Codable, Hashable, Sendable {
    var valueKeys: [String]
    var fieldKeys: [String]
    var itemCount: Int
    /// First item (or the values when there are no items), values cut to 80 chars.
    var sample: [String: String]

    init(_ result: RoleResult) {
        valueKeys = result.values.keys.sorted()
        fieldKeys = Array(Set(result.items.flatMap { $0.keys })).sorted()
        itemCount = result.items.count
        let first = result.items.first ?? result.values
        sample = first.mapValues { String($0.prefix(80)) }
    }
}

// MARK: - Report

struct RoleReport: Identifiable, Sendable {
    enum Status: String, Sendable { case passed, drifted, failed }

    var role: StepRole
    var status: Status
    var snapshot: RoleSnapshot?
    var issues: [String]
    var trace: [StepTrace]

    var id: String { role.rawValue }
}

// MARK: - Runner

enum RegressionRunner {

    static func run(recipe: Recipe, transport: RecipeTransport,
                    samples: [String: String], goldens: [String: RoleSnapshot]) async -> [RoleReport] {
        let used = Set(recipe.steps.map(\.role))
        let roles = StepRole.allCases.filter { $0 != .helper && used.contains($0) }
        let inputs = (recipe.healthSamples ?? [:]).merging(samples) { _, new in new }
        let interpreter = RecipeInterpreter(recipe: recipe, transport: transport)

        var reports: [RoleReport] = []
        for role in roles {
            do {
                let result = try await interpreter.run(role: role, inputs: inputs)
                let snap = RoleSnapshot(result)
                if result.values.isEmpty && result.items.isEmpty {
                    reports.append(RoleReport(role: role, status: .failed, snapshot: snap,
                                              issues: ["nothing extracted"], trace: result.trace))
                    continue
                }
                let issues = compare(snap, to: goldens[role.rawValue])
                reports.append(RoleReport(role: role, status: issues.isEmpty ? .passed : .drifted,
                                          snapshot: snap, issues: issues, trace: result.trace))
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
                reports.append(RoleReport(role: role, status: .failed, snapshot: nil,
                                          issues: [message], trace: []))
            }
        }
        return reports
    }

    private static func compare(_ now: RoleSnapshot, to golden: RoleSnapshot?) -> [String] {
        guard let golden else { return [] }
        var issues: [String] = []
        for k in Set(golden.valueKeys).subtracting(now.valueKeys).sorted() { issues.append("value “\(k)” is gone") }
        for k in Set(golden.fieldKeys).subtracting(now.fieldKeys).sorted() { issues.append("field “\(k)” is gone") }
        if golden.itemCount > 0, now.itemCount * 2 < golden.itemCount {
            issues.append("items dropped from \(golden.itemCount) to \(now.itemCount)")
        }
        return issues
    }
}

// MARK: - Golden store

enum GoldenStore {

    private static var dir: URL {
        let d = PlaygroundStore.shared.root.appendingPathComponent("goldens", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private static func file(_ id: UUID) -> URL { dir.appendingPathComponent("\(id.uuidString).json") }

    static func load(_ recipeID: UUID) -> [String: RoleSnapshot] {
        guard let data = try? Data(contentsOf: file(recipeID)) else { return [:] }
        return (try? JSONDecoder().decode([String: RoleSnapshot].self, from: data)) ?? [:]
    }

    static func delete(_ recipeID: UUID) {
        try? FileManager.default.removeItem(at: file(recipeID))
    }

    static func save(_ snapshots: [String: RoleSnapshot], for recipeID: UUID) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        guard let data = try? encoder.encode(snapshots) else { return }
        try? data.write(to: file(recipeID), options: .atomic)
    }
}
