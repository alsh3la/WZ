//
//  RecipeTemplate.swift
//  Addon Playground — Stage 2 (task 2.2)
//
//  `{{name}}`, `{{ name | filter | filter:arg }}`, `{{name?}}` (empty when missing).
//  Filters are separated by " | " (spaces required, so regex arguments may contain `|`).
//

import Foundation

enum Template {

    static func render(_ template: String, vars: [String: String], base: URL? = nil) throws -> String {
        var out = ""
        var rest = Substring(template)
        while let open = rest.range(of: "{{") {
            out += rest[..<open.lowerBound]
            let afterOpen = rest[open.upperBound...]
            guard let close = afterOpen.range(of: "}}") else { throw RecipeError.templateSyntax(template) }
            out += try evaluate(String(afterOpen[..<close.lowerBound]), vars: vars, base: base)
            rest = afterOpen[close.upperBound...]
        }
        out += rest
        return out
    }

    /// Variable names a template references (used by the Stage 3 builder and for validation).
    static func variables(in template: String) -> [String] {
        var names: [String] = []
        var rest = Substring(template)
        while let open = rest.range(of: "{{") {
            let afterOpen = rest[open.upperBound...]
            guard let close = afterOpen.range(of: "}}") else { break }
            let expr = String(afterOpen[..<close.lowerBound])
            var name = (expr.components(separatedBy: " | ").first ?? "").trimmingCharacters(in: .whitespaces)
            if name.hasSuffix("?") { name.removeLast() }
            if !name.isEmpty, !names.contains(name) { names.append(name) }
            rest = afterOpen[close.upperBound...]
        }
        return names
    }

    private static func evaluate(_ expr: String, vars: [String: String], base: URL?) throws -> String {
        let parts = expr.components(separatedBy: " | ").map { $0.trimmingCharacters(in: .whitespaces) }
        guard var name = parts.first, !name.isEmpty else { throw RecipeError.templateSyntax(expr) }
        var optional = false
        if name.hasSuffix("?") { optional = true; name.removeLast() }
        let filters = Array(parts.dropFirst())

        var value: String
        if let v = vars[name] {
            value = v
        } else if optional || filters.contains(where: { $0.hasPrefix("default:") }) {
            value = ""
        } else {
            throw RecipeError.missingVariable(name)
        }
        for f in filters { value = try Filters.apply(f, to: value, base: base) }
        return value
    }
}

// MARK: - Filters

enum Filters {

    /// trim · lower · upper · urlencode · slug · base64 · b64decode · json · absurl · origin · default:X · prefix:X · suffix:X
    /// · replace:from=>to · regex:pattern (group 1, else whole match) · int
    /// · add:N · mul:N (page index / offset arithmetic, e.g. `{{ page | add:-1 | mul:24 }}`)
    ///
    /// `b64decode` is the inverse of `base64` (standard or URL-safe alphabet, padding optional) and returns "" for
    /// anything that isn't valid base64 / UTF-8. Sites hide their player lists this way: a hidden
    /// `<input name="servers" value="eyJ…">` decodes to JSON, which a following `regex:` filter can pick a URL from.
    static func apply(_ spec: String, to value: String, base: URL?) throws -> String {
        let name: String
        let arg: String?
        if let i = spec.firstIndex(of: ":") {
            name = String(spec[..<i])
            arg = String(spec[spec.index(after: i)...])
        } else {
            name = spec
            arg = nil
        }

        switch name {
        case "trim":      return value.trimmingCharacters(in: .whitespacesAndNewlines)
        case "lower":     return value.lowercased()
        case "upper":     return value.uppercased()
        case "urlencode": return urlEncode(value)
        case "slug":      return slug(value)
        case "base64":    return Data(value.utf8).base64EncodedString()
        case "b64decode": return base64Decode(value)
        case "json":      return jsonEscape(value)
        case "int":       return String(value.filter { ($0.isASCII && $0.isNumber) || $0 == "-" })   // ASCII only, like the Worker
        case "add":
            guard let n = Int(arg ?? ""), let v = Int(value.trimmingCharacters(in: .whitespaces)) else { return value }
            return String(v + n)
        case "mul":
            guard let n = Int(arg ?? ""), let v = Int(value.trimmingCharacters(in: .whitespaces)) else { return value }
            return String(v * n)
        case "default":   return value.isEmpty ? (arg ?? "") : value
        case "prefix":    return value.isEmpty ? value : (arg ?? "") + value
        case "suffix":    return value.isEmpty ? value : value + (arg ?? "")
        case "origin":    // https://host:port of a URL (for Origin / Referer headers)
            guard let c = URLComponents(string: value), let scheme = c.scheme, let host = c.host else { return value }
            return "\(scheme)://\(host)" + (c.port.map { ":\($0)" } ?? "")
        case "absurl":
            guard let base else { return value }
            return URL(string: value, relativeTo: base)?.absoluteURL.absoluteString ?? value
        case "replace":
            guard let arg, let r = arg.range(of: "=>") else { throw RecipeError.templateSyntax(spec) }
            return value.replacingOccurrences(of: String(arg[..<r.lowerBound]), with: String(arg[r.upperBound...]))
        case "regex":
            guard let arg else { throw RecipeError.templateSyntax(spec) }
            return try Rx.matches(arg, in: value, group: nil).first ?? ""
        default:
            throw RecipeError.unknownFilter(name)
        }
    }

    private static let unreserved = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    static func urlEncode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s
    }

    /// Tolerant like the Worker's `unb64`: URL-safe alphabet accepted, stray characters dropped, padding restored.
    static func base64Decode(_ s: String) -> String {
        var t = String(s.map { c -> Character in c == "-" ? "+" : (c == "_" ? "/" : c) })
        t = t.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "/") }
        if t.count % 4 == 1 { t.removeLast() }
        t += String(repeating: "=", count: (4 - t.count % 4) % 4)
        guard let data = Data(base64Encoded: t) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Keeps letters/digits of any script (Arabic, Turkish, …), turns everything else into single dashes.
    static func slug(_ s: String) -> String {
        var out = ""
        var lastDash = true
        for scalar in s.lowercased().unicodeScalars {
            if isLetterOrNumber(scalar) {
                out.unicodeScalars.append(scalar)
                lastDash = false
            } else if !lastDash {
                out.append("-")
                lastDash = true
            }
        }
        return out.hasSuffix("-") ? String(out.dropLast()) : out
    }

    /// \p{L}\p{N} like the Worker's slug. CharacterSet.alphanumerics also keeps marks (Arabic diacritics).
    private static func isLetterOrNumber(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    /// Escapes a string for embedding inside a JSON string literal (no surrounding quotes).
    static func jsonEscape(_ s: String) -> String {
        guard let data = try? JSONEncoder().encode(s), let text = String(data: data, encoding: .utf8),
              text.count >= 2 else { return s }
        return String(text.dropFirst().dropLast())
    }
}

// MARK: - Regex helper

enum Rx {
    /// Compiled patterns, reused across items and runs (a list rule used to recompile per item).
    private static let cache = NSCache<NSString, NSRegularExpression>()

    static func compile(_ pattern: String, options: NSRegularExpression.Options = []) throws -> NSRegularExpression {
        let key = "\(options.rawValue)|\(pattern)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        do {
            let re = try NSRegularExpression(pattern: pattern, options: options)
            cache.setObject(re, forKey: key)
            return re
        } catch { throw RecipeError.badRegex(pattern) }
    }

    /// All matches; `group` defaults to 1 when the pattern has a capture group, else 0.
    static func matches(_ pattern: String, in text: String, group: Int?,
                        options: NSRegularExpression.Options = []) throws -> [String] {
        let re = try compile(pattern, options: options)
        let ns = text as NSString
        let g = group ?? (re.numberOfCaptureGroups >= 1 ? 1 : 0)
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let r = m.range(at: min(g, m.numberOfRanges - 1))
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
    }
}
