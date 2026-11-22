//
//  ThunderPlanner.swift
//  Pure planning: rules + file facts → an ordered, conflict-checked Plan. No side effects, so a
//  plan doubles as the dry-run / preview.
//
//  • First matching rule wins for each file (rules are evaluated in list order).
//  • Idempotent: results are stamped with the rule fingerprint (xattr) and skipped next time;
//    a file already where the rule would put it produces no op.
//  • Conflicts: on-disk targets follow the rule's policy; two files wanting one target are
//    de-duplicated (" (2)") or skipped; a target that another op vacates is not a conflict.
//  • Ordering: chains of one file stay in order; an op waits for the op that vacates its target;
//    cycles (A→B, B→A) and case-only renames go through a hidden temp hop.
//  • Chunked: `add` takes facts in batches; only matched files are kept.
//

import Foundation
import UniformTypeIdentifiers

// MARK: - Inputs

nonisolated struct ThunderResolvedRule: Hashable, Sendable {
    let rule: ThunderRule
    let roots: [URL]
    let fingerprint: String

    init(rule: ThunderRule, roots: [URL]) {
        self.rule = rule
        self.roots = roots
        self.fingerprint = rule.fingerprint
    }
}

nonisolated struct ThunderPlanEnvironment: Sendable {
    var libraryRoot: URL
    var scopeGuard: ThunderScopeGuard
    /// Keys (ThunderNaming.key) of files that have at least one duplicate.
    var duplicates: Set<String> = []
    /// Lowercased base name → folder holding a file it should sit next to (moveBesideMatch).
    var siblings: [String: URL] = [:]
    var exists: @Sendable (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    var now: Date = Date()

    init(libraryRoot: URL, scopeGuard: ThunderScopeGuard) {
        self.libraryRoot = libraryRoot
        self.scopeGuard = scopeGuard
    }
}

// MARK: - Condition evaluation

nonisolated final class ThunderMatcher {
    private var regexCache: [String: NSRegularExpression] = [:]
    private var typeCache: [String: UTType] = [:]
    let duplicates: Set<String>
    let now: Date

    init(duplicates: Set<String> = [], now: Date = Date()) {
        self.duplicates = duplicates
        self.now = now
    }

    func matches(_ c: ThunderCondition, _ f: ThunderFileFacts) -> Bool {
        switch c {
        case .always:               return true
        case .all(let list):        return list.allSatisfy { matches($0, f) }
        case .any(let list):        return list.contains { matches($0, f) }
        case .not(let inner):       return !matches(inner, f)
        case .conformsTo(let id):
            guard let want = utType(id) else { return false }
            let own = f.typeIdentifier.flatMap { utType($0) } ?? UTType(filenameExtension: f.ext)
            return own?.conforms(to: want) ?? false
        case .category(let k):      return f.kind == k
        case .ext(let list):
            let e = f.ext.lowercased()
            return !e.isEmpty && list.contains { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". *")) == e }
        case .name(let m):          return text(m, f.name)
        case .size(let op, let n):  return op.test(f.size, n)
        case .date(let field, let op, let d):
            guard let v = f.date(field) else { return false }
            return op.test(v, d)
        case .age(let field, let op, let days):
            guard let v = f.date(field) else { return false }
            return op.test(now.timeIntervalSince(v) / 86_400, Double(days))
        case .path(let m):          return text(m, f.relativePath)
        case .parent(let m):        return text(m, f.parentName)
        case .hasTag(let t):        return f.tags.contains { $0.caseInsensitiveCompare(t) == .orderedSame }
        case .exifDate(let op, let d):
            guard let v = f.meta.exifDate else { return false }
            return op.test(v, d)
        case .exifCamera(let m):
            guard let cam = f.meta.camera else { return false }
            return text(m, cam)
        case .exifHasGPS(let want): return (f.meta.hasGPS ?? false) == want
        case .audio(let field, let m):
            let value: String?
            switch field {
            case .artist: value = f.meta.artist
            case .album:  value = f.meta.album
            case .year:   value = f.meta.year.map(String.init)
            }
            guard let value else { return false }
            return text(m, value)
        case .videoDuration(let op, let s):
            guard let d = f.meta.duration else { return false }
            return op.test(d, s)
        case .videoHeight(let op, let h):
            guard f.kind == .videos, let v = f.meta.pixelHeight else { return false }
            return op.test(v, h)
        case .isDuplicate:          return duplicates.contains(ThunderNaming.key(f.url))
        }
    }

    func text(_ m: ThunderTextMatch, _ s: String) -> Bool {
        let opts: String.CompareOptions = m.caseSensitive ? [] : [.caseInsensitive, .diacriticInsensitive]
        switch m.mode {
        case .contains: return m.pattern.isEmpty || s.range(of: m.pattern, options: opts) != nil
        case .equals:   return s.compare(m.pattern, options: opts) == .orderedSame
        case .prefix:   return m.pattern.isEmpty || s.range(of: m.pattern, options: opts.union(.anchored)) != nil
        case .suffix:   return m.pattern.isEmpty || s.range(of: m.pattern, options: opts.union([.anchored, .backwards])) != nil
        case .regex:
            guard let r = regex(m) else { return false }
            return r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
        case .glob:
            return fnmatch(m.pattern, s, m.caseSensitive ? 0 : FNM_CASEFOLD) == 0
        }
    }

    static func isValidRegex(_ pattern: String) -> Bool {
        (try? NSRegularExpression(pattern: pattern)) != nil
    }

    private func regex(_ m: ThunderTextMatch) -> NSRegularExpression? {
        let key = (m.caseSensitive ? "1" : "0") + m.pattern
        if let r = regexCache[key] { return r }
        let r = try? NSRegularExpression(pattern: m.pattern, options: m.caseSensitive ? [] : [.caseInsensitive])
        if let r { regexCache[key] = r }
        return r
    }

    private func utType(_ id: String) -> UTType? {
        if let t = typeCache[id] { return t }
        let t = UTType(id)
        if let t { typeCache[id] = t }
        return t
    }
}

// MARK: - Planner

nonisolated struct ThunderPlanner {
    private nonisolated enum Step {
        case relocate(dir: URL?, rename: ThunderTemplate?)
        case copy(dir: URL)
        case tag(add: [String], remove: [String])
        case trash
        case extract(dir: URL?, trashArchive: Bool)
        case createFolder(URL)
        case setDates(created: Date?, modified: Date?)
    }

    private nonisolated struct Draft {
        let facts: ThunderFileFacts
        let rule: Int
        let steps: [Step]
    }

    let rules: [ThunderResolvedRule]
    let env: ThunderPlanEnvironment
    private let matcher: ThunderMatcher
    private let formatters = ThunderFormatterCache()
    private var drafts: [Draft] = []
    private var scanned = 0
    private var alreadyDone = 0
    private var warnings: [String] = []
    private var warned = Set<String>()

    init(rules: [ThunderResolvedRule], env: ThunderPlanEnvironment) {
        self.rules = rules
        self.env = env
        self.matcher = ThunderMatcher(duplicates: env.duplicates, now: env.now)
    }

    /// Convenience: plan everything at once.
    static func plan(_ facts: [ThunderFileFacts], rules: [ThunderResolvedRule],
                     env: ThunderPlanEnvironment) -> ThunderPlan {
        var p = ThunderPlanner(rules: rules, env: env)
        p.add(facts)
        return p.finish()
    }

    // MARK: Matching

    mutating func add(_ chunk: [ThunderFileFacts]) {
        for f in chunk {
            scanned += 1
            for (i, rr) in rules.enumerated() where rr.rule.enabled {
                guard let root = Self.root(of: rr, for: f.url) else { continue }
                if f.stamps.contains(rr.fingerprint) { alreadyDone += 1; break }
                guard matcher.matches(rr.rule.condition, f) else { continue }
                if let steps = buildSteps(rr, f, root: root), !steps.isEmpty {
                    drafts.append(Draft(facts: f, rule: i, steps: steps))
                }
                break
            }
        }
    }

    /// Root of the rule that contains `url` (respects non-recursive scopes).
    static func root(of rr: ThunderResolvedRule, for url: URL) -> URL? {
        let p = url.standardizedFileURL.path
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        var best: URL?
        for r in rr.roots {
            let rp = r.standardizedFileURL.path
            guard p.hasPrefix(rp + "/") else { continue }
            if !rr.rule.recursive && parent != rp { continue }
            if best == nil || rp.count > best!.standardizedFileURL.path.count { best = r }
        }
        return best
    }

    private mutating func warn(_ text: String) {
        guard warned.insert(text).inserted, warnings.count < 20 else { return }
        warnings.append(text)
    }

    private mutating func buildSteps(_ rr: ThunderResolvedRule, _ f: ThunderFileFacts, root: URL) -> [Step]? {
        var steps: [Step] = []
        var pendingDir: URL?
        var pendingRename: ThunderTemplate?
        func flush() {
            if pendingDir != nil || pendingRename != nil {
                steps.append(.relocate(dir: pendingDir, rename: pendingRename))
                pendingDir = nil
                pendingRename = nil
            }
        }
        do {
            loop: for action in rr.rule.actions {
                switch action {
                case .move(let t):
                    pendingDir = try folder(t, f, root)
                case .rename(let t):
                    let tpl = ThunderTemplate(t)
                    if let e = tpl.error { throw e }
                    pendingRename = tpl
                case .moveBesideMatch:
                    if let dir = env.siblings[f.baseName.lowercased()] { pendingDir = dir }
                case .copy(let t):
                    flush()
                    steps.append(.copy(dir: try folder(t, f, root)))
                case .tag(let add, let remove):
                    flush()
                    steps.append(.tag(add: add, remove: remove))
                case .trash:
                    pendingDir = nil
                    pendingRename = nil
                    steps.append(.trash)
                    break loop
                case .extract(let t, let trashArchive):
                    guard f.ext.lowercased() == "zip" else {
                        warn("“\(rr.rule.name)”: only .zip archives can be extracted.")
                        continue
                    }
                    flush()
                    steps.append(.extract(dir: try t.map { try folder($0, f, root) }, trashArchive: trashArchive))
                    if trashArchive { break loop }
                case .createFolder(let t):
                    steps.append(.createFolder(try folder(t, f, root)))
                case .setDates(let src):
                    flush()
                    let (c, m) = Self.dates(src, f)
                    let same: (Date?, Date?) -> Bool = { a, b in
                        guard let a else { return true }
                        guard let b else { return false }
                        return abs(a.timeIntervalSince(b)) < 1
                    }
                    if !(same(c, f.created) && same(m, f.modified)) {
                        steps.append(.setDates(created: c, modified: m))
                    }
                }
            }
            flush()
            return steps
        } catch let e as ThunderError {
            warn("“\(rr.rule.name)”: \(e.errorDescription ?? "invalid action")")
            return nil
        } catch {
            warn("“\(rr.rule.name)”: \(error.localizedDescription)")
            return nil
        }
    }

    private func folder(_ template: String, _ f: ThunderFileFacts, _ root: URL) throws -> URL {
        try ThunderFolderTemplate.resolve(template, facts: f, scopeRoot: root, libraryRoot: env.libraryRoot,
                                          formatters: formatters)
    }

    static func dates(_ src: ThunderDateSource, _ f: ThunderFileFacts) -> (Date?, Date?) {
        switch src {
        case .exifToBoth:        return (f.meta.exifDate, f.meta.exifDate)
        case .exifToModified:    return (nil, f.meta.exifDate)
        case .createdToModified: return (nil, f.created)
        case .modifiedToCreated: return (f.modified, nil)
        }
    }

    // MARK: Resolution

    private nonisolated struct Resolver {
        let env: ThunderPlanEnvironment
        var reserved = Set<String>()
        var vacated = Set<String>()
        var folders = Set<String>()

        func occupied(_ url: URL) -> Bool {
            let k = ThunderNaming.key(url)
            if reserved.contains(k) { return true }
            return env.exists(url) && !vacated.contains(k)
        }

        /// (final URL, conflict, replace, enabled)
        func resolve(_ target: URL, current: URL, policy: ThunderConflictPolicy)
            -> (URL, ThunderPlannedOp.Conflict, Bool, Bool) {
            let k = ThunderNaming.key(target)
            if k == ThunderNaming.key(current) { return (target, .none, false, true) }
            if reserved.contains(k) {
                switch policy {
                case .skip: return (target, .duplicateTarget, false, false)
                case .ask:  return (target, .needsDecision, false, false)
                case .keepBoth, .replace:
                    return (ThunderNaming.keepBoth(target) { !occupied($0) }, .duplicateTarget, false, true)
                }
            }
            if env.exists(target) && !vacated.contains(k) {
                switch policy {
                case .skip:     return (target, .exists, false, false)
                case .keepBoth: return (ThunderNaming.keepBoth(target) { !occupied($0) }, .renamed, false, true)
                case .replace:  return (target, .replacing, true, true)
                case .ask:      return (target, .needsDecision, false, false)
                }
            }
            return (target, .none, false, true)
        }
    }

    private func name(for f: ThunderFileFacts, rule: ThunderRule, current: URL, dir: URL,
                      template: ThunderTemplate?, resolver: Resolver) throws -> URL {
        guard let template else { return dir.appendingPathComponent(current.lastPathComponent) }
        func make(_ n: Int) throws -> URL {
            let rendered = try template.render(f, counter: n, formatters: formatters)
            let file = ThunderNaming.fileName(rendered: rendered, originalExt: f.ext,
                                              lowercaseExtension: rule.lowercaseExtensions)
            return dir.appendingPathComponent(file)
        }
        guard template.usesCounter else { return try make(1) }
        let currentKey = ThunderNaming.key(current)
        var n = 1
        while n < 1_000_000 {
            let candidate = try make(n)
            if ThunderNaming.key(candidate) == currentKey || !resolver.occupied(candidate) { return candidate }
            n += 1
        }
        throw ThunderError.collision(dir.path)
    }

    // MARK: Finish

    mutating func finish() -> ThunderPlan {
        var resolver = Resolver(env: env)

        // Pass 1: originals that will be moved away or trashed (so their paths are free targets).
        for d in drafts {
            let rule = rules[d.rule].rule
            for step in d.steps {
                if case .trash = step { resolver.vacated.insert(ThunderNaming.key(d.facts.url)); break }
                if case .extract(_, true) = step { resolver.vacated.insert(ThunderNaming.key(d.facts.url)); break }
                if case .relocate(let dir, let tpl) = step {
                    let target = (try? name(for: d.facts, rule: rule, current: d.facts.url,
                                            dir: dir ?? d.facts.url.deletingLastPathComponent(),
                                            template: tpl, resolver: Resolver(env: env)))
                    if let target, target.standardizedFileURL.path != d.facts.url.standardizedFileURL.path {
                        resolver.vacated.insert(ThunderNaming.key(d.facts.url))
                    }
                    break
                }
            }
        }

        // Pass 2: ops.
        var ops: [ThunderPlannedOp] = []
        var matched = 0
        for d in drafts {
            let rr = rules[d.rule]
            let rule = rr.rule
            let chainKey = d.facts.url.standardizedFileURL.path
            var current: URL? = d.facts.url
            var chain: [ThunderPlannedOp] = []
            var blocked = false

            func op(_ kind: ThunderPlannedOp.Kind, _ source: URL, _ dest: URL?) -> ThunderPlannedOp {
                ThunderPlannedOp(kind: kind, source: source, destination: dest, ruleID: rule.id,
                                 ruleFingerprint: rr.fingerprint, chainKey: chainKey, size: d.facts.size)
            }

            stepLoop: for step in d.steps {
                guard let cur = current, !blocked else { break }
                switch step {
                case .relocate(let dir, let tpl):
                    let targetDir = dir ?? cur.deletingLastPathComponent()
                    guard let target = try? name(for: d.facts, rule: rule, current: cur, dir: targetDir,
                                                 template: tpl, resolver: resolver) else {
                        warn("“\(rule.name)”: couldn't build a name for \(d.facts.name).")
                        blocked = true
                        continue
                    }
                    if target.standardizedFileURL.path == cur.standardizedFileURL.path { continue }
                    guard env.scopeGuard.contains(target) else {
                        warn("“\(rule.name)”: a destination is outside the allowed folders and was skipped.")
                        blocked = true
                        continue
                    }
                    let (dest, conflict, replace, enabled) = resolver.resolve(target, current: cur, policy: rule.conflict)
                    var o = op(.move, cur, dest)
                    o.conflict = conflict
                    o.replaceExisting = replace
                    o.enabled = enabled
                    chain.append(o)
                    if !enabled { blocked = true; continue }
                    resolver.reserved.insert(ThunderNaming.key(dest))
                    current = dest

                case .copy(let dir):
                    let target = dir.appendingPathComponent(cur.lastPathComponent)
                    if ThunderNaming.key(target) == ThunderNaming.key(cur) { continue }
                    guard env.scopeGuard.contains(target) else {
                        warn("“\(rule.name)”: a copy destination is outside the allowed folders and was skipped.")
                        continue
                    }
                    let (dest, conflict, replace, enabled) = resolver.resolve(target, current: cur, policy: rule.conflict)
                    var o = op(.copy, cur, dest)
                    o.conflict = conflict
                    o.replaceExisting = replace
                    o.enabled = enabled
                    o.stamp = dest
                    chain.append(o)
                    if enabled { resolver.reserved.insert(ThunderNaming.key(dest)) }

                case .tag(let add, let remove):
                    let have = Set(d.facts.tags.map { $0.lowercased() })
                    let addNew = add.filter { !$0.isEmpty && !have.contains($0.lowercased()) }
                    let removeHave = remove.filter { have.contains($0.lowercased()) }
                    guard !addNew.isEmpty || !removeHave.isEmpty else { continue }
                    var o = op(.tag, cur, nil)
                    o.tagsAdd = addNew
                    o.tagsRemove = removeHave
                    chain.append(o)

                case .trash:
                    chain.append(op(.trash, cur, nil))
                    current = nil
                    break stepLoop

                case .extract(let dir, let trashArchive):
                    let base = ThunderNaming.folderName(cur.deletingPathExtension().lastPathComponent)
                    let target = (dir ?? cur.deletingLastPathComponent()).appendingPathComponent(base, isDirectory: true)
                    guard env.scopeGuard.contains(target) else {
                        warn("“\(rule.name)”: an extract destination is outside the allowed folders and was skipped.")
                        continue
                    }
                    var dest = target
                    if resolver.occupied(target) {
                        let r = resolver
                        dest = ThunderNaming.keepBoth(target) { !r.occupied($0) }
                    }
                    var o = op(.extract, cur, dest)
                    o.trashArchive = trashArchive
                    o.conflict = dest == target ? .none : .renamed
                    chain.append(o)
                    resolver.reserved.insert(ThunderNaming.key(dest))
                    if trashArchive { current = nil; break stepLoop }

                case .createFolder(let url):
                    let k = ThunderNaming.key(url)
                    guard env.scopeGuard.contains(url), !env.exists(url), resolver.folders.insert(k).inserted else { continue }
                    var o = op(.createFolder, url, url)
                    o.chainKey = "folder:" + k
                    o.size = 0
                    ops.append(o)

                case .setDates(let c, let m):
                    var o = op(.setDates, cur, nil)
                    o.newCreated = c
                    o.newModified = m
                    chain.append(o)
                }
            }

            guard !chain.isEmpty else { continue }
            // Stamp where the original ends up, so the next run skips it.
            if let cur = current, !blocked, let last = chain.indices.last {
                if chain[last].kind == .copy { chain[last].stampSource = true }   // copy: source is `cur`
                else { chain[last].stamp = cur }
            }
            matched += 1
            ops.append(contentsOf: chain)
        }

        let ordered = Self.order(ops)
        let title = rules.count == 1 ? rules[0].rule.name : "\(rules.filter(\.rule.enabled).count) rules"
        return ThunderPlan(title: title, ruleIDs: rules.map(\.rule.id), ops: ordered,
                           scannedFiles: scanned, matchedFiles: matched, alreadyDone: alreadyDone,
                           warnings: warnings)
    }

    // MARK: Ordering

    /// Orders ops so every move waits for the op that frees its target, keeps each file's ops in
    /// sequence, and breaks cycles / case-only renames with hidden temp hops.
    static func order(_ input: [ThunderPlannedOp]) -> [ThunderPlannedOp] {
        var ops: [ThunderPlannedOp] = []
        ops.reserveCapacity(input.count)
        for o in input {
            if o.kind == .move, o.enabled, let dst = o.destination,
               ThunderNaming.key(dst) == ThunderNaming.key(o.source),
               dst.lastPathComponent != o.source.lastPathComponent {
                let (hop, rest) = split(o)
                ops.append(hop)
                ops.append(rest)
            } else {
                ops.append(o)
            }
        }

        var attempts = 0
        while true {
            let (sorted, leftover) = kahn(ops)
            if leftover.isEmpty { return sorted.map { ops[$0] } }
            attempts += 1
            // Break one cycle: the first enabled move still waiting goes through a temp hop.
            guard attempts <= ops.count,
                  let i = leftover.sorted().first(where: { ops[$0].kind == .move && ops[$0].enabled && !ops[$0].isTempHop })
            else {
                return sorted.map { ops[$0] } + leftover.sorted().map { ops[$0] }
            }
            let (hop, rest) = split(ops[i])
            ops[i] = rest
            ops.insert(hop, at: i)
        }
    }

    /// src → tmp (hidden, same folder) and tmp → original destination.
    private static func split(_ o: ThunderPlannedOp) -> (ThunderPlannedOp, ThunderPlannedOp) {
        let tmp = o.source.deletingLastPathComponent()
            .appendingPathComponent(ThunderPaths.tempPrefix + UUID().uuidString)
        var hop = o
        hop.id = UUID()
        hop.destination = tmp
        hop.isTempHop = true
        hop.conflict = .none
        hop.replaceExisting = false
        hop.stamp = nil
        var rest = o
        rest.source = tmp
        return (hop, rest)
    }

    /// Topological order (stable). Returns sorted indices and indices left in cycles.
    private static func kahn(_ ops: [ThunderPlannedOp]) -> ([Int], [Int]) {
        let n = ops.count
        var edges = [[Int]](repeating: [], count: n)
        var indegree = [Int](repeating: 0, count: n)
        func edge(_ a: Int, _ b: Int) { edges[a].append(b); indegree[b] += 1 }

        var lastInChain: [String: Int] = [:]
        var vacators: [String: Int] = [:]
        for (i, o) in ops.enumerated() {
            if let prev = lastInChain[o.chainKey] { edge(prev, i) }
            lastInChain[o.chainKey] = i
            let vacates = o.kind == .move || o.kind == .trash || (o.kind == .extract && o.trashArchive)
            if vacates && o.enabled { vacators[ThunderNaming.key(o.source)] = i }
        }
        for (i, o) in ops.enumerated() {
            guard let dst = o.destination, o.kind != .createFolder else { continue }
            if let v = vacators[ThunderNaming.key(dst)], v != i, ops[v].chainKey != o.chainKey { edge(v, i) }
        }

        var queue: [Int] = (0..<n).filter { indegree[$0] == 0 }
        var head = 0
        var out: [Int] = []
        out.reserveCapacity(n)
        while head < queue.count {
            let i = queue[head]
            head += 1
            out.append(i)
            for j in edges[i] {
                indegree[j] -= 1
                if indegree[j] == 0 { queue.append(j) }
            }
        }
        let done = Set(out)
        return (out, (0..<n).filter { !done.contains($0) })
    }
}
