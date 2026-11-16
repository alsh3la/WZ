//
//  CountdownIcon.swift
//  Grim
//
//  Created by rs on 13/11/2026.
//


//
//  CountdownIcon.swift
//  Grim
//
//  Icon model, catalog, title-based suggester and renderer used by CountdownIconPicker
//  and the countdown cards. Dependency-free SwiftUI, so it can also be added to the widget target.
//
//  Stored as a raw String in CountdownEvent.emoji:
//    "🎂"      -> .emoji("🎂")   (every pre-existing event stays valid)
//    "num:30"  -> .number(30)    (ringed number badge)
//    "sf:gift" -> .symbol("gift") (SF Symbol name)
//

import SwiftUI

// MARK: - Model

enum CountdownIcon: Hashable {
    case emoji(String)
    case number(Int)
    case symbol(String)

    private static let numberPrefix = "num:"
    private static let symbolPrefix = "sf:"

    init(raw: String) {
        if raw.hasPrefix(Self.numberPrefix),
           let n = Int(raw.dropFirst(Self.numberPrefix.count)), n > 0 {
            self = .number(n)
        } else if raw.hasPrefix(Self.symbolPrefix), raw.count > Self.symbolPrefix.count {
            self = .symbol(String(raw.dropFirst(Self.symbolPrefix.count)))
        } else {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            self = .emoji(t.isEmpty ? "🎉" : t)
        }
    }

    var raw: String {
        switch self {
        case .emoji(let e):  return e
        case .number(let n): return Self.numberPrefix + String(n)
        case .symbol(let name): return Self.symbolPrefix + name
        }
    }

    /// Plain-text form for places that can't draw the badge (notifications).
    var glyph: String {
        switch self {
        case .emoji(let e):  return e
        case .number(let n): return String(n)
        case .symbol:        return "⏳"   // notifications can't draw SF Symbols
        }
    }
}

// MARK: - Catalog

struct CountdownIconCategory: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let icons: [CountdownIcon]

    init(_ id: String, _ title: String, _ symbol: String, _ emojis: [String], symbols: [String] = []) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.icons = emojis.map { CountdownIcon.emoji($0) } + symbols.map { CountdownIcon.symbol($0) }
    }
}

enum CountdownIconCatalog {
    static let categories: [CountdownIconCategory] = [
        .init("birthday",  "Birthday",      "gift",
              ["🎂","🎁","🎈","🥳","🍰","🧁","🎊","👶"]),
        .init("celebrate", "Celebrate",     "party.popper",
              ["🎉","🎊","🥂","🍾","🎆","🎇","✨","🎄","🎃","🪅"]),
        .init("travel",    "Travel",        "airplane",
              ["✈️","🏖️","🌴","🗺️","🧳","🏝️","🚗","🚢","🏔️","⛺","🚆"]),
        .init("love",      "Love",          "heart",
              ["❤️","💍","💕","💐","🌹","💑","😍","👰","🤵"]),
        .init("work",      "Work & Study",  "briefcase",
              ["🎓","📚","💼","📝","🧑‍💻","📅","⏰","🏢","🔬"]),
        .init("sports",    "Sports & Fun",  "sportscourt",
              ["🏆","⚽","🏀","🏈","🎾","🏃","🎮","🎸","🎬","🎤","🎯","🔥"]),
        .init("faith",     "Faith",         "moon.stars",
              ["🕌","🌙","⭐","🕋","🕊️","⛪","🕍","📿","🤲"]),
        .init("life",      "Life",          "house",
              ["🏠","👶","🚀","💪","🩺","🐶","🌱","🔑","☀️","🎯"]),
        .init("symbols",   "Symbols",       "star.square",
              [], symbols: ["birthday.cake","gift","party.popper","airplane","car","tram","bed.double",
                            "heart","graduationcap","briefcase","book","laptopcomputer","trophy",
                            "figure.run","dumbbell","gamecontroller","music.note","film","camera",
                            "house","pawprint","leaf","moon.stars","star","bell","flag","mappin.and.ellipse",
                            "cart","creditcard","stethoscope"]),
    ]
}

// MARK: - Suggester

enum CountdownIconSuggester {

    private static let rules: [(keys: [String], icons: [String])] = [
        (["birthday", "bday", "born"],              ["🎂","sf:birthday.cake","🎁","🎈","🥳"]),
        (["anniversary", "wedding", "married"],     ["💍","💕","🥂","💐","sf:heart"]),
        (["graduat", "degree", "diploma"],          ["🎓","sf:graduationcap","🎉","📚"]),
        (["exam", "test", "finals", "study", "school", "class", "semester"], ["📚","📝","🎓"]),
        (["deadline", "due", "meeting", "project", "launch", "release"],     ["⏰","💼","🚀"]),
        (["work", "job", "interview", "office", "promotion"],                ["💼","🏢","🧑‍💻"]),
        (["flight", "trip", "travel", "vacation", "holiday", "tour", "visit"], ["✈️","sf:airplane","🧳","🗺️","🌴"]),
        (["beach", "summer", "island"],             ["🏖️","🏝️","☀️"]),
        (["hike", "camp", "mountain"],              ["🏔️","⛺"]),
        (["christmas", "xmas"],                     ["🎄","🎁","🎅"]),
        (["new year", "nye"],                       ["🎆","🥂","🎇"]),
        (["halloween"],                             ["🎃","👻"]),
        (["ramadan", "eid", "iftar", "hajj", "umrah"], ["🌙","🕌","🕋","⭐"]),
        (["easter", "church", "sunday"],            ["⛪","🕊️"]),
        (["diwali", "hanukkah"],                    ["🕍","✨","🎇"]),
        (["baby", "due date", "pregnan"],           ["👶","🍼"]),
        (["date", "valentine", "love"],             ["❤️","🌹","💕"]),
        (["match", "game", "final", "tournament", "league", "cup", "season"], ["🏆","sf:trophy","⚽","🎮"]),
        (["race", "run", "marathon", "gym", "workout", "fitness"],            ["🏃","sf:figure.run","💪","🔥"]),
        (["concert", "gig", "festival", "show", "party"],                     ["🎤","🎸","🎉"]),
        (["movie", "film", "premiere"],             ["🎬","🍿"]),
        (["move", "moving", "house", "apartment", "lease"],                   ["🏠","sf:house","🔑"]),
        (["doctor", "surgery", "appointment", "checkup"],                     ["🩺"]),
        (["dog", "puppy", "pet", "cat"],            ["🐶","🐱","sf:pawprint"]),
    ]

    static func suggestions(for title: String) -> [CountdownIcon] {
        let lower = title.lowercased()
        guard !lower.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        let tokens = lower.split { !$0.isLetter && !$0.isNumber }.map(String.init)

        var result: [CountdownIcon] = []
        func add(_ i: CountdownIcon) { if !result.contains(i) { result.append(i) } }

        func matches(_ key: String) -> Bool {
            key.contains(" ") ? lower.contains(key) : tokens.contains { $0.hasPrefix(key) }
        }

        for rule in rules where rule.keys.contains(where: matches) {
            rule.icons.forEach { add(CountdownIcon(raw: $0)) }
        }

        // Age badge goes right after the top keyword pick ("Sara 30th birthday" -> 🎂, 30, ...).
        let ageContext = ["birthday", "bday", "anniversary", "turns", "turning"].contains(where: matches)
        if let n = age(in: tokens, requireContext: !ageContext) {
            let badge = CountdownIcon.number(n)
            result.removeAll { $0 == badge }
            result.insert(badge, at: min(1, result.count))
        }
        return Array(result.prefix(10))
    }

    /// "30th", "30" (with birthday/anniversary context). 4-digit years are ignored.
    private static func age(in tokens: [String], requireContext: Bool) -> Int? {
        for t in tokens {
            let digits = t.prefix { $0.isNumber }
            guard !digits.isEmpty, let n = Int(digits), (1...120).contains(n) else { continue }
            let rest = t.dropFirst(digits.count)
            if ["st", "nd", "rd", "th"].contains(String(rest)) { return n }
            if rest.isEmpty && !requireContext { return n }
        }
        return nil
    }
}

// MARK: - View

struct CountdownIconView: View {
    let raw: String
    let accent: Color
    var size: CGFloat = 22

    var body: some View {
        switch CountdownIcon(raw: raw) {
        case .emoji(let e):
            Text(e).font(.system(size: size))
        case .symbol(let name):
            if UIImage(systemName: name) != nil {
                Image(systemName: name)
                    .font(.system(size: size * 0.9, weight: .semibold))
                    .foregroundColor(accent)
            } else {
                Text("🎉").font(.system(size: size))
            }
        case .number(let n):
            Text("\(n)")
                .font(.system(size: size * 0.55, weight: .bold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .foregroundColor(accent)
                .frame(width: size * 1.25, height: size * 1.25)
                .overlay(Circle().strokeBorder(accent, lineWidth: max(1.5, size * 0.09)))
        }
    }
}