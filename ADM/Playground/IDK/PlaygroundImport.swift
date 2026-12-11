//
//  PlaygroundBundle.swift
//  Grim
//
//  Created by rs on 25/10/2026.
//


//
//  PlaygroundImport.swift
//  Addon Playground — re-importable bundles + import of drafts / sessions / recipes
//
//  Export ▸ "Draft Bundle" / "Session Bundle" write ONE .json file that holds everything (steps, recordings, bodies,
//  recipe), so it can be imported back losslessly. Import ▸ accepts:
//    • a bundle (.json, format "playground-bundle")        → a NEW draft or session (never overwrites)
//    • a plain recipe JSON (Share ▸ Recipe JSON)           → applied to the ACTIVE draft (steps matched by id)
//    • the Markdown draft export (its "Recipe JSON" block) → same as a plain recipe
//  Cookies / Authorization values are redacted on export; on a recipe import the redacted values are restored
//  from the recipe currently saved for that draft.
//

import UIKit

struct PlaygroundBundle: Codable {
    var format = "playground-bundle"
    var version = 1
    var draft: RecipeDraft?
    var session: RecordingSession?
    var recipe: Recipe?
    /// body file name (SHA-256) → text
    var bodies: [String: String] = [:]
}

@MainActor
enum PlaygroundImport {

    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    struct Outcome {
        var message: String
        var isSession: Bool
    }

    static let redacted = "‹redacted›"
    private static let secret: Set<String> = ["cookie", "authorization", "set-cookie", "proxy-authorization", "x-csrf-token"]

    // MARK: Scrubbing

    private static func scrubbed(_ h: [String: String]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: h.map { ($0.key, secret.contains($0.key.lowercased()) ? redacted : $0.value) })
    }

    static func scrub(_ ex: RecordedExchange) -> RecordedExchange {
        var e = ex
        e.cookies = []
        e.requestHeaders = scrubbed(e.requestHeaders)
        e.inferredHeaders = scrubbed(e.inferredHeaders)
        e.responseHeaders = scrubbed(e.responseHeaders)
        return e
    }

    static func scrub(_ recipe: Recipe) -> Recipe {
        var r = recipe
        r.seedCookies = nil
        for i in r.steps.indices {
            if let h = r.steps[i].request.headers { r.steps[i].request.headers = scrubbed(h) }
        }
        return r
    }

    /// Puts back the values a scrubbed recipe lost (seed cookies, redacted headers), from the recipe it replaces.
    private static func restoreSecrets(in new: inout Recipe, from old: Recipe?) {
        guard let old else { return }
        if new.seedCookies == nil { new.seedCookies = old.seedCookies }
        for i in new.steps.indices {
            guard let before = old.steps.first(where: { $0.id == new.steps[i].id }),
                  let headers = new.steps[i].request.headers else { continue }
            for (k, v) in headers where v == redacted {
                if let original = before.request.headers?[k] { new.steps[i].request.headers?[k] = original }
            }
        }
    }

    // MARK: Export

    static func bundle(draft d: RecipeDraft) -> Data? {
        var draft = d
        draft.steps = d.steps.map { var s = $0; s.exchange = scrub(s.exchange); return s }
        var b = PlaygroundBundle()
        b.draft = draft
        b.recipe = PlaygroundStore.shared.loadRecipe(d.id).map(scrub)
        b.bodies = bodies(for: draft.steps.map(\.exchange))
        return encode(b)
    }

    static func bundle(session s: RecordingSession) -> Data? {
        var session = s
        session.exchanges = s.exchanges.map(scrub)
        var b = PlaygroundBundle()
        b.session = session
        b.bodies = bodies(for: session.exchanges)
        return encode(b)
    }

    private static func bodies(for exchanges: [RecordedExchange]) -> [String: String] {
        var out: [String: String] = [:]
        for ex in exchanges {
            for ref in [ex.bodyRef, ex.renderedBodyRef].compactMap({ $0 }) where out[ref] == nil {
                if let text = PlaygroundStore.shared.loadBody(ref) { out[ref] = text }
            }
        }
        return out
    }

    private static func encode(_ b: PlaygroundBundle) -> Data? {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try? enc.encode(b)
    }

    static func share(_ data: Data, name: String, from vc: UIViewController, source: UIView) {
        let slug = String(name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.prefix(40))
        let stamp = Int(Date().timeIntervalSince1970)
        InspectorExport.share(data: data, filename: "\(slug)-\(stamp).pgbundle.json", from: vc, source: source)
    }

    // MARK: Import

    static func run(url: URL, recorder: PlaygroundRecorder) throws -> Outcome {
        guard let data = try? Data(contentsOf: url) else { throw Failure(message: "Couldn't read that file.") }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601

        if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if obj["format"] as? String == "playground-bundle" {
                do { return try importBundle(try dec.decode(PlaygroundBundle.self, from: data), recorder: recorder) }
                catch let f as Failure { throw f }
                catch { throw Failure(message: "The bundle is damaged: \(error.localizedDescription)") }
            }
            if obj["steps"] != nil { return try importRecipe(try decodeRecipe(data), recorder: recorder) }
            throw Failure(message: "That JSON is neither a bundle nor a recipe.")
        }

        // Markdown export: take its "Recipe JSON" block.
        if let text = String(data: data, encoding: .utf8), let json = recipeBlock(in: text) {
            return try importRecipe(try decodeRecipe(Data(json.utf8)), recorder: recorder)
        }
        throw Failure(message: "Unrecognised file. Use a bundle, a recipe JSON, or a draft export (.md).")
    }

    private static func decodeRecipe(_ data: Data) throws -> Recipe {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        do { return try dec.decode(Recipe.self, from: data) }
        catch { throw Failure(message: "The recipe JSON is invalid: \(error.localizedDescription)") }
    }

    /// The JSON inside "## Recipe JSON" ▸ ~~~~json … ~~~~ (or a ```json fence).
    private static func recipeBlock(in text: String) -> String? {
        let start = text.range(of: "## Recipe JSON")?.upperBound ?? text.startIndex
        for (open, close) in [("~~~~json\n", "\n~~~~"), ("```json\n", "\n```")] {
            guard let o = text.range(of: open, range: start..<text.endIndex),
                  let c = text.range(of: close, range: o.upperBound..<text.endIndex) else { continue }
            return String(text[o.upperBound..<c.lowerBound])
        }
        return nil
    }

    private static func importBundle(_ b: PlaygroundBundle, recorder: PlaygroundRecorder) throws -> Outcome {
        for text in b.bodies.values { _ = PlaygroundStore.shared.storeBody(text) }   // content-addressed: names match the refs

        if var d = b.draft {
            d.id = UUID()
            d.name += " (imported)"
            d.updated = Date()
            recorder.importDraft(d)
            if var r = b.recipe {
                r.id = d.id
                r.name = d.name
                PlaygroundStore.shared.save(r)
            }
            return Outcome(message: "Imported draft “\(d.name)” with \(d.steps.count) step(s)" + (b.recipe == nil ? "." : " and its recipe."),
                           isSession: false)
        }
        if var s = b.session {
            s.id = UUID()
            s.name += " (imported)"
            recorder.importSession(s)
            return Outcome(message: "Imported session “\(s.name)” with \(s.exchanges.count) request(s).", isSession: true)
        }
        throw Failure(message: "The bundle holds neither a draft nor a session.")
    }

    /// Applies a recipe to the ACTIVE draft: steps are matched by id; secrets the file lacks are kept from the old recipe.
    private static func importRecipe(_ recipe: Recipe, recorder: PlaygroundRecorder) throws -> Outcome {
        guard let draft = recorder.activeDraft else {
            throw Failure(message: "No active draft. Import a draft bundle first, or select the draft this recipe belongs to.")
        }
        let draftIDs = Set(Recipe.skeleton(from: draft).steps.map(\.id))
        let matched = recipe.steps.filter { draftIDs.contains($0.id) }.count
        guard matched > 0 else {
            throw Failure(message: "None of the recipe's step ids (\(recipe.steps.map(\.id).joined(separator: ", "))) exist in “\(draft.name)” (\(draftIDs.sorted().joined(separator: ", "))).")
        }

        var r = recipe
        restoreSecrets(in: &r, from: PlaygroundStore.shared.loadRecipe(draft.id))
        r.id = draft.id
        PlaygroundStore.shared.save(r)
        PlaygroundStore.shared.flush()
        PlaygroundPanelViewController.forget(recipeID: draft.id)   // rebuild the editor from the file just saved

        let ignored = recipe.steps.count - matched
        var msg = "Applied the recipe to “\(draft.name)”: \(matched) step(s) updated."
        if ignored > 0 { msg += " \(ignored) step(s) not in this draft were ignored." }
        let missing = draftIDs.subtracting(recipe.steps.map(\.id))
        if !missing.isEmpty { msg += " Steps left as they were: " + missing.sorted().joined(separator: ", ") + "." }
        return Outcome(message: msg, isSession: false)
    }
}