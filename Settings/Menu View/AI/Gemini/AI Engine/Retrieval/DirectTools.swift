//
//  DirectTools.swift
//  Retrieval — direct, structured, free data tools. The router tries these FIRST: a weather
//  question gets numbers from a weather API, not a guess from a model or a scraped page.
//
//    WeatherTool     Open-Meteo forecast + geocoding (free, no key, non-commercial use,
//                    <10,000 calls/day; data CC BY 4.0 → "Weather data by Open-Meteo.com")
//    LocalTimeTool   device clock + the time-zone database (geocoding via Open-Meteo)
//    CurrencyTool    existing GeminiCurrency (open.er-api.com)
//
//  Add a tool: conform to DirectTool and append it to DirectToolRegistry.standard(fetcher:).
//

import Foundation

struct DirectToolMatch: Sendable, Equatable {
    var toolID: String
    /// What the tool extracted ("Manama, Bahrain", "USD→BHD"…).
    var subject: String
    /// True when this tool's data fully answers the question (weather → yes; context → no).
    var answersFully: Bool
}

protocol DirectTool: Sendable {
    var id: String { get }
    /// Shown to the user as the retrieval method ("Open-Meteo weather API").
    var methodName: String { get }
    func match(_ question: String, assessment: FreshnessAssessment) -> DirectToolMatch?
    func run(_ match: DirectToolMatch, question: String, now: Date) async throws -> [RetrievedSource]
}

struct DirectToolRegistry: Sendable {
    var tools: [DirectTool]

    static func standard(fetcher: PageFetching,
                         currency: @escaping @Sendable (String, Date) async -> RetrievedSource? = {
                             await APIDataSourceService.currencySource(for: $0, now: $1)
                         }) -> DirectToolRegistry {
        let geocoder = OpenMeteoGeocoder(fetcher: fetcher)
        return DirectToolRegistry(tools: [WeatherTool(fetcher: fetcher, geocoder: geocoder),
                                          LocalTimeTool(geocoder: geocoder),
                                          CurrencyTool(rate: currency)])
    }

    func matches(_ question: String, assessment: FreshnessAssessment) -> [(DirectTool, DirectToolMatch)] {
        tools.compactMap { tool in tool.match(question, assessment: assessment).map { (tool, $0) } }
    }
}

enum DirectToolError: LocalizedError, Equatable {
    case noLocation
    case placeNotFound(String)
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .noLocation:          return "Which city? Add a place to the question, or set a default location in Settings."
        case .placeNotFound(let p): return "Couldn’t find a place called “\(p)”."
        case .badResponse(let m):  return "The data service returned an unexpected answer (\(m))."
        }
    }
}

// MARK: - Location extraction (shared)

enum LocationExtractor {
    /// "weather today in Bahrain", "forecast for Paris tomorrow", "what time is it in New York?", "الطقس في البحرين"
    static func place(in question: String) -> String? {
        let patterns = [
            #"\b(?:in|for|at|near|around)\s+([\p{L}][\p{L}\p{M}\s\.'’,-]{1,60}?)(?=\s+(?:today|tonight|tomorrow|now|right now|this week|this weekend|currently|please|like|be)\b|[\?\.!,]|$)"#,
            #"(?:في|ب)\s*([\p{Arabic}\s]{2,40}?)(?=\s+(?:اليوم|الآن|غدا|غداً)|[؟\?\.!]|$)"#,
            // "Paris weather", "Bahrain's weather today", but not "What's the weather" / "Today's forecast".
            #"^(?!(?:what|whats|what's|what’s|how|is|will|does|do|tell|show|give|get|check|the|today|today's|today’s|tomorrow|tomorrow's|current|hey|please|can|could|local)\b)([\p{L}][\p{L}\s\.'’-]{1,40}?)(?:'s|’s)?\s+(?:weather|forecast|temperature|time)\b"#,
        ]
        for p in patterns {
            guard let r = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) else { continue }
            let ns = question as NSString
            if let m = r.firstMatch(in: question, range: NSRange(location: 0, length: ns.length)) {
                var place = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
                for filler in [" the", " my", " our"] where place.lowercased().hasSuffix(filler) { place = String(place.dropLast(filler.count)) }
                if place.lowercased().hasPrefix("the ") { place = String(place.dropFirst(4)) }
                let lowered = place.lowercased()
                let notPlaces = ["general", "english", "celsius", "fahrenheit", "detail", "short", "summary", "my area", "here"]
                if !place.isEmpty, !notPlaces.contains(lowered) { return place }
            }
        }
        return nil
    }

    /// Countries resolve to their capital (geocoders return cities, not countries).
    static let capitals: [String: String] = [
        "bahrain": "Manama, Bahrain", "البحرين": "Manama, Bahrain",
        "saudi arabia": "Riyadh, Saudi Arabia", "ksa": "Riyadh, Saudi Arabia", "السعودية": "Riyadh, Saudi Arabia",
        "uae": "Abu Dhabi, United Arab Emirates", "united arab emirates": "Abu Dhabi, United Arab Emirates", "الإمارات": "Abu Dhabi, United Arab Emirates",
        "qatar": "Doha, Qatar", "قطر": "Doha, Qatar", "kuwait": "Kuwait City, Kuwait", "الكويت": "Kuwait City, Kuwait",
        "oman": "Muscat, Oman", "عمان": "Muscat, Oman", "egypt": "Cairo, Egypt", "مصر": "Cairo, Egypt",
        "jordan": "Amman, Jordan", "الأردن": "Amman, Jordan", "lebanon": "Beirut, Lebanon", "iraq": "Baghdad, Iraq",
        "turkey": "Ankara, Turkey", "türkiye": "Ankara, Turkey", "iran": "Tehran, Iran", "india": "New Delhi, India",
        "pakistan": "Islamabad, Pakistan", "japan": "Tokyo, Japan", "china": "Beijing, China", "south korea": "Seoul, South Korea",
        "uk": "London, United Kingdom", "united kingdom": "London, United Kingdom", "england": "London, United Kingdom",
        "france": "Paris, France", "germany": "Berlin, Germany", "italy": "Rome, Italy", "spain": "Madrid, Spain",
        "usa": "Washington, United States", "united states": "Washington, United States", "us": "Washington, United States",
        "canada": "Ottawa, Canada", "australia": "Canberra, Australia", "brazil": "Brasília, Brazil", "russia": "Moscow, Russia",
        "morocco": "Rabat, Morocco", "tunisia": "Tunis, Tunisia", "algeria": "Algiers, Algeria", "yemen": "Sanaa, Yemen",
        "syria": "Damascus, Syria", "palestine": "Ramallah, Palestine", "philippines": "Manila, Philippines",
        "indonesia": "Jakarta, Indonesia", "malaysia": "Kuala Lumpur, Malaysia", "thailand": "Bangkok, Thailand",
    ]

    static func normalized(_ place: String) -> String {
        capitals[place.lowercased().trimmingCharacters(in: .whitespaces)] ?? place
    }
}

// MARK: - Geocoding (Open-Meteo, GeoNames data)

struct GeoPlace: Sendable, Equatable {
    var name: String
    var country: String?
    var admin1: String?
    var latitude: Double
    var longitude: Double
    var timezone: String?
    var displayName: String { [name, admin1 != name ? admin1 : nil, country].compactMap { $0 }.joined(separator: ", ") }
}

actor OpenMeteoGeocoder {
    private let fetcher: PageFetching
    private var cache: [String: GeoPlace] = [:]

    init(fetcher: PageFetching) { self.fetcher = fetcher }

    private struct Response: Decodable {
        struct R: Decodable {
            var name: String; var latitude: Double; var longitude: Double
            var country: String?; var country_code: String?; var admin1: String?
            var timezone: String?; var feature_code: String?; var population: Int?
        }
        var results: [R]?
    }

    /// "Manama, Bahrain" → searches "Manama" and prefers results whose country/region matches "Bahrain".
    func locate(_ raw: String) async throws -> GeoPlace {
        let query = LocationExtractor.normalized(raw)
        if let hit = cache[query.lowercased()] { return hit }
        let parts = query.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let name = parts.first ?? query
        let qualifier = parts.dropFirst().first?.lowercased()

        var comps = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        comps.queryItems = [URLQueryItem(name: "name", value: name), URLQueryItem(name: "count", value: "10"),
                            URLQueryItem(name: "language", value: "en"), URLQueryItem(name: "format", value: "json")]
        guard let url = comps.url else { throw DirectToolError.placeNotFound(raw) }
        let raw2 = try await fetcher.fetchRaw(url, accept: "application/json", respectRobots: false)
        let results = (try? JSONDecoder().decode(Response.self, from: raw2.data))?.results ?? []
        let filtered = results.filter { r in
            guard let q = qualifier else { return true }
            if r.country_code?.lowercased() == q { return true }
            return [r.country, r.admin1].compactMap { $0?.lowercased() }.contains { $0.contains(q) || q.contains($0) }
        }
        let pool = filtered.isEmpty ? results : filtered
        // Prefer capitals / large populated places.
        guard let best = pool.max(by: { score($0) < score($1) }) else { throw DirectToolError.placeNotFound(raw) }
        let place = GeoPlace(name: best.name, country: best.country, admin1: best.admin1,
                             latitude: best.latitude, longitude: best.longitude, timezone: best.timezone)
        cache[query.lowercased()] = place
        return place
    }

    private func score(_ r: Response.R) -> Double {
        var s = log10(Double(max(r.population ?? 1, 1)))
        if r.feature_code == "PPLC" { s += 3 } else if r.feature_code?.hasPrefix("PPLA") == true { s += 1 }
        return s
    }
}

// MARK: - Weather

struct WeatherTool: DirectTool {
    let id = "weather"
    let methodName = "Open-Meteo weather API"
    let fetcher: PageFetching
    let geocoder: OpenMeteoGeocoder
    /// Used when the question names no place ("what's the weather today?").
    var defaultLocation: @Sendable () -> String? = { UserDefaults.standard.string(forKey: "ai.intel.defaultLocation") }

    func match(_ question: String, assessment: FreshnessAssessment) -> DirectToolMatch? {
        let q = " " + question.lowercased() + " "
        // The detector decides it's a weather question; a stray "storm" or "rain" alone doesn't.
        let strongCue = FreshnessDetector.weatherWords.contains { FreshnessDetector.containsWord($0, in: q) }
        guard assessment.category == .weather || strongCue else { return nil }
        let place = LocationExtractor.place(in: question) ?? defaultLocation() ?? ""
        return DirectToolMatch(toolID: id, subject: place, answersFully: true)
    }

    private struct Forecast: Decodable {
        struct Current: Decodable {
            var time: String?
            var temperature_2m: Double?
            var relative_humidity_2m: Double?
            var apparent_temperature: Double?
            var weather_code: Int?
            var wind_speed_10m: Double?
            var precipitation: Double?
            var is_day: Int?
        }
        struct Daily: Decodable {
            var time: [String]?
            var temperature_2m_max: [Double?]?
            var temperature_2m_min: [Double?]?
            var weather_code: [Int?]?
            var precipitation_probability_max: [Double?]?
        }
        var timezone: String?
        var current: Current?
        var daily: Daily?
    }

    func run(_ match: DirectToolMatch, question: String, now: Date) async throws -> [RetrievedSource] {
        guard !match.subject.isEmpty else { throw DirectToolError.noLocation }
        let place = try await geocoder.locate(match.subject)
        var comps = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        comps.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.4f", place.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.4f", place.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,wind_speed_10m,precipitation,is_day"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min,weather_code,precipitation_probability_max"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: "3"),
        ]
        guard let url = comps.url else { throw DirectToolError.badResponse("url") }
        let raw = try await fetcher.fetchRaw(url, accept: "application/json", respectRobots: false)
        guard let f = try? JSONDecoder().decode(Forecast.self, from: raw.data), let c = f.current else {
            throw DirectToolError.badResponse("forecast")
        }

        func n(_ v: Double?, _ unit: String) -> String { v.map { String(format: "%.0f", $0) + unit } ?? "n/a" }
        var lines: [String] = []
        let observed = c.time ?? "unknown time"
        lines.append("Current conditions in \(place.displayName) (model time \(observed), \(f.timezone ?? place.timezone ?? "local time")): "
                     + "\(Self.describe(c.weather_code)), \(n(c.temperature_2m, "°C")) (feels like \(n(c.apparent_temperature, "°C"))), "
                     + "humidity \(n(c.relative_humidity_2m, "%")), wind \(n(c.wind_speed_10m, " km/h")), precipitation \(c.precipitation.map { String(format: "%.1f mm", $0) } ?? "n/a").")
        if let d = f.daily, let days = d.time {
            for (i, day) in days.enumerated().prefix(3) {
                let label = i == 0 ? "Today" : i == 1 ? "Tomorrow" : day
                let hi = d.temperature_2m_max?[aiSafe: i] ?? nil, lo = d.temperature_2m_min?[aiSafe: i] ?? nil
                let code = d.weather_code?[aiSafe: i] ?? nil
                let rain = d.precipitation_probability_max?[aiSafe: i] ?? nil
                lines.append("\(label) (\(day)): \(Self.describe(code)), high \(n(hi, "°C")), low \(n(lo, "°C")), chance of rain \(n(rain, "%")).")
            }
        }
        lines.append("Weather data by Open-Meteo.com (CC BY 4.0); location from GeoNames.")
        let observedDate = c.time.flatMap { Self.parseLocal($0, tz: f.timezone) }
        var source = RetrievedSource(id: "", url: URL(string: "https://open-meteo.com/")!,
                                     title: "Weather for \(place.displayName) – Open-Meteo",
                                     domain: "open-meteo.com", publishedAt: observedDate, retrievedAt: now,
                                     excerpt: lines.joined(separator: "\n"), origin: .weatherAPI, authority: .primary)
        source.relevance = 1
        if observedDate == nil { source.flag(.missingPublicationDate) }
        return [source]
    }

    static func parseLocal(_ s: String, tz: String?) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz.flatMap(TimeZone.init(identifier:)) ?? TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f.date(from: s)
    }

    /// WMO weather interpretation codes (Open-Meteo docs).
    static func describe(_ code: Int?) -> String {
        switch code {
        case 0: return "Clear sky"
        case 1: return "Mainly clear"
        case 2: return "Partly cloudy"
        case 3: return "Overcast"
        case 45, 48: return "Fog"
        case 51, 53, 55: return "Drizzle"
        case 56, 57: return "Freezing drizzle"
        case 61: return "Slight rain"
        case 63: return "Moderate rain"
        case 65: return "Heavy rain"
        case 66, 67: return "Freezing rain"
        case 71, 73, 75, 77: return "Snow"
        case 80, 81: return "Rain showers"
        case 82: return "Violent rain showers"
        case 85, 86: return "Snow showers"
        case 95: return "Thunderstorm"
        case 96, 99: return "Thunderstorm with hail"
        case .some(let other): return "Weather code \(other)"
        case .none: return "Conditions unknown"
        }
    }
}

// MARK: - Local time

struct LocalTimeTool: DirectTool {
    let id = "localTime"
    let methodName = "Device clock + time-zone database"
    let geocoder: OpenMeteoGeocoder

    func match(_ question: String, assessment: FreshnessAssessment) -> DirectToolMatch? {
        let q = " " + question.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        let asksTime = FreshnessDetector.localTimePhrases.contains { q.contains($0) }
        guard asksTime, let place = LocationExtractor.place(in: question) else { return nil }
        return DirectToolMatch(toolID: id, subject: place, answersFully: true)
    }

    func run(_ match: DirectToolMatch, question: String, now: Date) async throws -> [RetrievedSource] {
        let place = try await geocoder.locate(match.subject)
        guard let tzID = place.timezone, let tz = TimeZone(identifier: tzID) else { throw DirectToolError.badResponse("time zone") }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "EEEE d MMMM yyyy, HH:mm"
        let offset = Double(tz.secondsFromGMT(for: now)) / 3600
        let text = "Local time in \(place.displayName): \(f.string(from: now)) (\(tzID), UTC\(offset >= 0 ? "+" : "")\(offset == offset.rounded() ? String(Int(offset)) : String(offset)))."
            + " Computed on the device from its clock and the time-zone database."
        return [RetrievedSource(id: "", url: URL(string: "https://www.iana.org/time-zones")!, title: "Local time – \(place.displayName)",
                                domain: "device clock", publishedAt: now, retrievedAt: now, excerpt: text,
                                origin: .deviceClock, authority: .primary, relevance: 1)]
    }
}

// MARK: - Currency (reuses GeminiCurrency)

struct CurrencyTool: DirectTool {
    let id = "currency"
    let methodName = "Exchange-rate API"
    var rate: @Sendable (String, Date) async -> RetrievedSource? = { await APIDataSourceService.currencySource(for: $0, now: $1) }

    func match(_ question: String, assessment: FreshnessAssessment) -> DirectToolMatch? {
        let codes = question.uppercased().components(separatedBy: CharacterSet.letters.inverted)
            .filter { $0.count == 3 && GeminiCurrency.isCode($0) }
        guard codes.count >= 2 else { return nil }
        return DirectToolMatch(toolID: id, subject: "\(codes[0])→\(codes[1])", answersFully: true)
    }

    func run(_ match: DirectToolMatch, question: String, now: Date) async throws -> [RetrievedSource] {
        guard let s = await rate(question, now) else {
            throw DirectToolError.badResponse("exchange rate")
        }
        return [s]
    }
}

extension Array {
    subscript(aiSafe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
