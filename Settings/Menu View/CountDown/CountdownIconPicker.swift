//
//  CountdownIconPicker.swift
//  Grim
//
//  Created by rs on 13/11/2026.
//


//
//  CountdownIconPicker.swift
//  Grim (app target only)
//
//  The "ICON" section of the Add / Edit / Import countdown sheets. Uses CountdownIcon.swift.
//
//   • Suggested – smart picks from the title ("Sara 30th birthday" -> 30 badge, cake, gift ...)
//   • Category chips – Birthday, Celebrate, Travel, Love, Work & Study, Sports & Fun, Faith, Life
//   • Age badge – a ringed number with a stepper (birthdays, anniversaries)
//   • Symbols – SF Symbols category; Custom – type any emoji or SF Symbol name
//
//  While `autoPick` is on and the person hasn't chosen an icon yet, the top suggestion is applied
//  as they type the title. Tapping any icon turns that off.
//

import SwiftUI

struct CountdownIconPicker: View {
    @Binding var raw: String
    let title: String
    let accent: Color
    var autoPick: Bool = true

    @State private var selectedCategory: String?
    @State private var userPicked: Bool
    @State private var autoApplied = false
    @State private var age = 30
    @State private var customEmoji = ""

    private static let suggestedID = "suggested"
    private static let customID = "custom"

    init(raw: Binding<String>, title: String, accent: Color, autoPick: Bool = true) {
        _raw = raw
        self.title = title
        self.accent = accent
        self.autoPick = autoPick
        _userPicked = State(initialValue: !autoPick)
        if case .number(let n) = CountdownIcon(raw: raw.wrappedValue) {
            _age = State(initialValue: n)
        }
    }

    // MARK: Derived

    private var current: CountdownIcon { CountdownIcon(raw: raw) }

    private var suggestions: [CountdownIcon] { CountdownIconSuggester.suggestions(for: title) }

    private var activeCategory: String {
        if let selectedCategory {
            if selectedCategory == Self.suggestedID && suggestions.isEmpty {
                return CountdownIconCatalog.categories[0].id
            }
            return selectedCategory
        }
        return suggestions.isEmpty ? CountdownIconCatalog.categories[0].id : Self.suggestedID
    }

    private var rowIcons: [CountdownIcon] {
        if activeCategory == Self.suggestedID { return suggestions }
        let base = CountdownIconCatalog.categories.first { $0.id == activeCategory }?.icons ?? []
        // Birthdays get the number badge up front.
        return activeCategory == "birthday" ? [.number(age)] + base : base
    }

    private var isNumber: Bool {
        if case .number = current { return true }
        return false
    }

    // MARK: Body

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if autoApplied && !userPicked {
                Label("Picked for you. Tap any icon to change it.", systemImage: "sparkles")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(accent)
            }

            categoryChips

            if activeCategory == Self.customID {
                customField
            } else {
                iconRow
            }

            if isNumber { ageStepper }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .onAppear { applyAuto() }
        .onChange(of: title) { _, _ in applyAuto() }
    }

    // MARK: Pieces

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if !suggestions.isEmpty {
                    chip(id: Self.suggestedID, title: "Suggested", symbol: "sparkles")
                }
                ForEach(CountdownIconCatalog.categories) { c in
                    chip(id: c.id, title: c.title, symbol: c.symbol)
                }
                chip(id: Self.customID, title: "Custom", symbol: "face.smiling")
            }
        }
    }

    private func chip(id: String, title: String, symbol: String) -> some View {
        let on = activeCategory == id
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) { selectedCategory = id }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .foregroundColor(on ? accent : LibraryTheme.secondary)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(Capsule().fill(on ? accent.opacity(0.16) : LibraryTheme.bar))
            .overlay(Capsule().strokeBorder(on ? accent.opacity(0.45) : Color.white.opacity(0.08), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var iconRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(rowIcons, id: \.self) { icon in
                    tile(icon)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func tile(_ icon: CountdownIcon) -> some View {
        let selected = current == icon
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                raw = icon.raw
                userPicked = true
                if case .number(let n) = icon { age = n }
            }
        } label: {
            CountdownIconView(raw: icon.raw, accent: accent, size: 22)
                .frame(width: 46, height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(selected ? accent.opacity(0.18) : LibraryTheme.bar)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(selected ? accent.opacity(0.5) : Color.white.opacity(0.08), lineWidth: 1)
                        )
                )
                .scaleEffect(selected ? 1.08 : 1.0)
        }
        .buttonStyle(.plain)
    }

    private var ageStepper: some View {
        HStack(spacing: 12) {
            Text("Number badge")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(LibraryTheme.secondary)
            Spacer()
            Text("\(age)")
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(.white)
            Stepper("", value: $age, in: 1...120)
                .labelsHidden()
        }
        .onChange(of: age) { _, new in
            if isNumber {
                raw = CountdownIcon.number(new).raw
                userPicked = true
            }
        }
    }

    private var customField: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Emoji or SF Symbol name", text: $customEmoji)
                .font(.system(size: 22))
                .tint(accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10).fill(LibraryTheme.bar))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onChange(of: customEmoji) { _, new in
                    guard let first = new.first else { return }
                    // ASCII letters -> SF Symbol name; applied once it resolves to a real symbol.
                    if first.isASCII && first.isLetter {
                        let name = new.trimmingCharacters(in: .whitespaces)
                        if UIImage(systemName: name) != nil {
                            raw = CountdownIcon.symbol(name).raw
                            userPicked = true
                        }
                        return
                    }
                    let one = String(first)
                    if customEmoji != one { customEmoji = one }
                    raw = one
                    userPicked = true
                }
            Text("Emoji keyboard (🌐) for an emoji, or type an SF Symbol name (e.g. airplane).")
                .font(.system(size: 11))
                .foregroundColor(LibraryTheme.secondary)
        }
    }

    // MARK: Smart pick

    private func applyAuto() {
        guard !userPicked, let top = suggestions.first, current != top else { return }
        raw = top.raw
        if case .number(let n) = top { age = n }
        autoApplied = true
    }
}
