//
//  GameBrainGamesSheet.swift
//  Grim
//
//  Created by rs on 05/11/2026.
//


//
//  GameBrainGamesSheet.swift
//  Grim
//
//  "Games" management sheet: search by name, look up by ID, following list,
//  IGDB (Twitch) credentials and GameBrain API key.
//

import SwiftUI

// MARK: - Games sheet (search · ID lookup · following · API key)

struct GameBrainGamesSheet: View {
    @ObservedObject private var store = GameBrainNewsStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var idText = ""
    @State private var found: GameBrainGame?
    @State private var lookedUp = false
    @State private var copiedID: Int?
    @State private var keyDraft = ""
    @State private var editingKey = false
    @State private var igdbIDDraft = ""
    @State private var igdbSecretDraft = ""
    @State private var editingIGDB = false

    private var idValue: Int? { Int(idText.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil } }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("GameBrain Games")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button("Done") { dismiss() }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(gbAccent)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)

            List {
                if !store.hasKey || editingKey { keySection }
                if store.hasKey {
                    searchSection
                    idSection
                    followingSection
                    igdbSection
                    accountSection
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Color(white: 0.08).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDragIndicator(.visible)
        // Debounced type-ahead: a new keystroke cancels the previous wait.
        .task(id: query) {
            guard trimmedQuery.count >= 2 else { store.clearSuggestions(); return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await store.suggest(trimmedQuery)
        }
    }

    // MARK: Sections

    private var keySection: some View {
        Section {
            SecureField("", text: $keyDraft, prompt: Text("Paste your API key").foregroundColor(.gray))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundColor(.white)
                .listRowBackground(rowBackground)
            Button {
                store.setAPIKey(keyDraft)
                keyDraft = ""
                editingKey = false
            } label: {
                Text("Save Key").font(.system(size: 14, weight: .semibold)).foregroundColor(gbAccent)
            }
            .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            .listRowBackground(rowBackground)
        } header: {
            Text("API Key")
        } footer: {
            Text("Free keys at gamebrain.co/api. The key is stored in the Keychain.")
        }
    }

    private var searchSection: some View {
        Section("Find by Name") {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundColor(.gray)
                TextField("", text: $query, prompt: Text("e.g. Elden Ring").foregroundColor(.gray))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundColor(.white)
                if store.isSearching { ProgressView().controlSize(.small) }
            }
            .listRowBackground(rowBackground)

            if !trimmedQuery.isEmpty {
                ForEach(store.suggestions) { gameRow($0) }
            }
        }
    }

    private var idSection: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: "number").foregroundColor(.gray)
                TextField("", text: $idText, prompt: Text("GameBrain game ID").foregroundColor(.gray))
                    .keyboardType(.numberPad)
                    .foregroundColor(.white)
                    .onChange(of: idText) { _, _ in found = nil; lookedUp = false }
                Button(action: lookUp) {
                    Text("Look Up")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(gbAccent))
                }
                .buttonStyle(.borderless)
                .disabled(idValue == nil || store.isSearching)
                .opacity(idValue == nil ? 0.5 : 1)
            }
            .listRowBackground(rowBackground)

            if let found {
                gameRow(found)
            } else if lookedUp, let error = store.lastError {
                Text(error.localizedDescription)
                    .font(.system(size: 12)).foregroundColor(.red.opacity(0.9))
                    .listRowBackground(rowBackground)
            }
        } header: {
            Text("Look Up by ID")
        } footer: {
            Text("Every game row shows its ID. Tap the ID to copy it.")
        }
    }

    private var followingSection: some View {
        Section("Following (\(store.trackedGames.count))") {
            if store.trackedGames.isEmpty {
                Text("No games yet. Search above or look up an ID.")
                    .font(.system(size: 13)).foregroundColor(.gray)
                    .listRowBackground(rowBackground)
            } else {
                ForEach(store.trackedGames) { game in
                    gameRow(game)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                withAnimation { store.untrack(game) }
                            } label: { Label("Unfollow", systemImage: "trash") }
                        }
                }
            }
        }
    }

    private var igdbSection: some View {
        Section {
            if !store.hasIGDB || editingIGDB {
                TextField("", text: $igdbIDDraft, prompt: Text("Twitch Client ID").foregroundColor(.gray))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundColor(.white)
                    .listRowBackground(rowBackground)
                SecureField("", text: $igdbSecretDraft, prompt: Text("Twitch Client Secret").foregroundColor(.gray))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundColor(.white)
                    .listRowBackground(rowBackground)
                Button {
                    store.setIGDBCredentials(clientID: igdbIDDraft, secret: igdbSecretDraft)
                    igdbIDDraft = ""
                    igdbSecretDraft = ""
                    editingIGDB = false
                } label: {
                    Text("Save IGDB Credentials").font(.system(size: 14, weight: .semibold)).foregroundColor(gbAccent)
                }
                .disabled(igdbIDDraft.trimmingCharacters(in: .whitespaces).isEmpty
                          || igdbSecretDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                .listRowBackground(rowBackground)
                if editingIGDB {
                    Button { editingIGDB = false } label: {
                        Text("Cancel").font(.system(size: 14, weight: .medium)).foregroundColor(.white.opacity(0.85))
                    }
                    .listRowBackground(rowBackground)
                }
            } else {
                Label("IGDB connected", systemImage: "checkmark.seal.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(gbReleased)
                    .listRowBackground(rowBackground)
                Button { editingIGDB = true } label: {
                    Text("Replace Credentials").font(.system(size: 14, weight: .medium)).foregroundColor(.white.opacity(0.85))
                }
                .listRowBackground(rowBackground)
                Button(role: .destructive) {
                    store.setIGDBCredentials(clientID: nil, secret: nil)
                } label: {
                    Text("Remove IGDB Credentials").font(.system(size: 14, weight: .medium))
                }
                .listRowBackground(rowBackground)
            }
        } header: {
            Text("Release Dates (IGDB)")
        } footer: {
            Text("Game data and real release dates come from IGDB (free Twitch app: dev.twitch.tv/console, then paste its Client ID and Secret), so daily GameBrain use stays cheap. Stored in the Keychain.")
        }
    }

    private var accountSection: some View {
        Section {
            if let left = store.quotaLeft {
                HStack {
                    Text("Tokens left today").foregroundColor(.white.opacity(0.85))
                    Spacer()
                    Text(left.formatted(.number.precision(.fractionLength(0...1))))
                        .foregroundColor(gbAccent)
                        .monospacedDigit()
                }
                .font(.system(size: 14))
                .listRowBackground(rowBackground)
            }
            Button { editingKey.toggle() } label: {
                Text(editingKey ? "Cancel Key Change" : "Replace API Key")
                    .font(.system(size: 14, weight: .medium)).foregroundColor(.white.opacity(0.85))
            }
            .listRowBackground(rowBackground)
            Button(role: .destructive) {
                store.setAPIKey(nil)
                editingKey = false
            } label: {
                Text("Remove API Key").font(.system(size: 14, weight: .medium))
            }
            .listRowBackground(rowBackground)
        } header: {
            Text("Account")
        } footer: {
            Text("GameBrain tokens are used for news (1 per followed game, at most every 6 h) and name search (0.1). Release dates, screenshots, platforms and ratings come from IGDB for free. GameBrain details (1 token, once) are only a fallback for games IGDB doesn't know.")
        }
    }

    // MARK: Rows

    private var rowBackground: Color { Color.white.opacity(0.05) }

    private func gameRow(_ game: GameBrainGame) -> some View {
        let tracked = store.isTracked(game)
        // Prefer the freshest copy (it may have a release date) over a bare search suggestion.
        let shown = store.game(id: game.id) ?? game
        var parts = [shown.year.map { String($0) }, shown.genre].compactMap { $0 }
        if shown.releaseDate != nil { parts.append(shown.countdownText()) }
        let detail = parts.joined(separator: " · ")

        return HStack(spacing: 10) {
            GBArt(url: shown.imageURL)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(shown.name)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundColor(.gray)
                        .lineLimit(1)
                }
                Button { copyID(shown.id) } label: {
                    HStack(spacing: 4) {
                        Text("ID \(shown.id)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        Image(systemName: copiedID == shown.id ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundColor(copiedID == shown.id ? .white : gbAccent)
                }
                .buttonStyle(.borderless)
            }

            Spacer(minLength: 0)

            GBHeartButton(game: shown)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation { tracked ? store.untrack(shown) : store.track(shown) }
            } label: {
                Text(tracked ? "Following" : "Follow")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(tracked ? .white.opacity(0.7) : .black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(tracked ? Color.white.opacity(0.1) : gbAccent))
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 2)
        .listRowBackground(rowBackground)
    }

    // MARK: Actions

    private func lookUp() {
        guard let id = idValue else { return }
        found = nil
        Task {
            found = await store.lookUp(id: id)
            lookedUp = true
        }
    }

    private func copyID(_ id: Int) {
        UIPasteboard.general.string = String(id)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation { copiedID = id }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withAnimation { if copiedID == id { copiedID = nil } }
        }
    }
}