//
//  GeminiCurrency.swift
//  Grim
//
//  Created by rs on 26/10/2026.
//


//
//  GeminiCurrency.swift
//  Gemini engine — instant currency conversion (no Gemini request needed).
//
//  Typing "100 usd to bhd" in the chat is answered locally from live rates.
//  Gemini can also call it as a tool inside a longer conversation.
//
//  Rates: open.er-api.com (ExchangeRate-API open endpoint, no key, updated about daily).
//

import Foundation

enum GeminiCurrency {

    struct Request: Equatable {
        var amount: Double
        var from: String
        var to: String
    }

    struct Quote {
        var request: Request
        var rate: Double
        var result: Double
        var updated: Date?

        /// "100 USD = 37.60 BHD" + rate line.
        var formatted: String {
            let r = request
            let line1 = "**\(GeminiCurrency.number(r.amount, fixed: true)) \(r.from) = \(GeminiCurrency.number(result, fixed: true)) \(r.to)**"
            var line2 = "1 \(r.from) = \(GeminiCurrency.number(rate, fixed: false)) \(r.to)"
            if let updated {
                line2 += " · rates from \(updated.formatted(date: .abbreviated, time: .omitted))"
            }
            return line1 + "\n" + line2 + "\nRates by ExchangeRate-API"
        }
    }

    enum Failure: LocalizedError {
        case unknownCurrency(String)
        case network(String)

        var errorDescription: String? {
            switch self {
            case .unknownCurrency(let c): return "I don’t have a rate for “\(c)”."
            case .network(let m):         return "Couldn’t get exchange rates (\(m))."
            }
        }
    }

    // MARK: Parsing

    private static let pattern = try! NSRegularExpression(
        pattern: #"^\s*(?:([0-9][0-9,]*(?:\.[0-9]+)?)\s*)?([A-Za-z]{3})\s*(?:to|in|into|=>|->|→|=)\s*([A-Za-z]{3})\s*\??\s*$"#,
        options: [.caseInsensitive])

    /// "100 usd to bhd", "usd to eur", "250.5 EUR in GBP". Only real ISO codes count, so "cat to dog" goes to Gemini.
    static func parse(_ text: String) -> Request? {
        let ns = text as NSString
        guard let m = pattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        var amount = 1.0
        if m.range(at: 1).location != NSNotFound {
            let raw = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: ",", with: "")
            guard let value = Double(raw), value.isFinite else { return nil }
            amount = value
        }
        let from = ns.substring(with: m.range(at: 2)).uppercased()
        let to = ns.substring(with: m.range(at: 3)).uppercased()
        guard isCode(from), isCode(to) else { return nil }
        return Request(amount: amount, from: from, to: to)
    }

    private static let codes = Set(Locale.commonISOCurrencyCodes.map { $0.uppercased() })
    static func isCode(_ s: String) -> Bool { codes.contains(s.uppercased()) }

    // MARK: Fetching

    private struct Response: Decodable {
        var result: String
        var rates: [String: Double]?
        var time_last_update_unix: TimeInterval?
        var errorType: String?
        enum CodingKeys: String, CodingKey {
            case result, rates, time_last_update_unix
            case errorType = "error-type"
        }
    }

    private struct Table {
        var rates: [String: Double]
        var updated: Date?
        var fetched: Date
    }

    private actor Cache {
        private var tables: [String: Table] = [:]
        func get(_ base: String) -> Table? {
            guard let t = tables[base], Date().timeIntervalSince(t.fetched) < 3600 else { return nil }
            return t
        }
        func set(_ base: String, _ table: Table) { tables[base] = table }
    }
    private static let cache = Cache()

    static func convert(_ request: Request) async throws -> Quote {
        let table = try await rates(base: request.from)
        guard let rate = table.rates[request.to] else { throw Failure.unknownCurrency(request.to) }
        return Quote(request: request, rate: rate, result: request.amount * rate, updated: table.updated)
    }

    private static func rates(base: String) async throws -> Table {
        if let cached = await cache.get(base) { return cached }
        guard let url = URL(string: "https://open.er-api.com/v6/latest/\(base)") else { throw Failure.unknownCurrency(base) }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.network("server error") }
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            guard decoded.result == "success", let rates = decoded.rates else {
                if decoded.errorType == "unsupported-code" { throw Failure.unknownCurrency(base) }
                throw Failure.network(decoded.errorType ?? "no data")
            }
            let table = Table(rates: rates,
                              updated: decoded.time_last_update_unix.map { Date(timeIntervalSince1970: $0) },
                              fetched: Date())
            await cache.set(base, table)
            return table
        } catch let failure as Failure {
            throw failure
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Failure.network((error as? URLError)?.localizedDescription ?? error.localizedDescription)
        }
    }

    // MARK: Formatting

    static func number(_ value: Double, fixed: Bool) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US")
        if fixed {
            f.minimumFractionDigits = 2
            f.maximumFractionDigits = abs(value) < 1 ? 4 : 2
        } else {
            f.usesSignificantDigits = true
            f.maximumSignificantDigits = 6
        }
        return f.string(from: NSNumber(value: value)) ?? String(value)
    }
}