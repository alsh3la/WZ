//
//  PosterView.swift
//  Wz
//
//  Created by rs on 13/10/2026.
//


//
//  OMDBViews.swift
//  Wz
//
//  UI for OMDB data:
//  • PosterView        – cached poster with icon fallback
//  • OMDBInfoCard      – poster, chips, plot and facts (used by movie sheet + TV detail)
//  • MovieDetailSheet  – movie info sheet with Play button
//  • OMDBKeySheet      – enter / change the OMDB API key

import SwiftUI
import UIKit

// MARK: - Poster

struct PosterView: View {
    let urlString: String?
    let width: CGFloat
    let height: CGFloat
    let symbol: String

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color(red: 0.09, green: 0.16, blue: 0.30)
                Image(systemName: symbol)
                    .font(.system(size: min(width, height) * 0.4, weight: .semibold))
                    .foregroundStyle(
                        LinearGradient(colors: AppHeaderTheme.eyebrowGradient, startPoint: .top, endPoint: .bottom)
                    )
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: width * 0.14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: width * 0.14, style: .continuous).stroke(Color.white.opacity(0.08)))
        .task(id: urlString) { image = await PosterLoader.load(urlString) }
    }
}

// MARK: - Info card

struct OMDBInfoCard: View {
    let title: String
    let info: OMDBInfo?
    let symbol: String
    let isMissing: Bool
    var onSetupKey: () -> Void = {}
    /// When set, shows a "Source" button (next to IMDb) to pick the match by search / IMDb ID.
    var onEditSource: (() -> Void)? = nil

    @ObservedObject private var omdb = OMDBStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                PosterView(urlString: info?.posterURL, width: 118, height: 174, symbol: symbol)
                VStack(alignment: .leading, spacing: 10) {
                    chips
                    if let r = info?.ratingText {
                        HStack(spacing: 6) {
                            Image(systemName: "star.fill").foregroundColor(.yellow)
                            Text(r).font(.system(size: 20, weight: .bold, design: .rounded)).foregroundColor(.white)
                            Text("/ 10").font(.caption).foregroundColor(.white.opacity(0.45))
                        }
                        if let v = info?.votesText {
                            Text("\(v) votes on IMDb").font(.caption).foregroundColor(.white.opacity(0.45))
                        }
                    }
                    if let g = info?.genreText {
                        Text(g).font(.subheadline).foregroundColor(.white.opacity(0.7))
                    }
                    HStack(spacing: 8) {
                        if let url = info?.imdbURL {
                            Link(destination: url) {
                                Label("IMDb", systemImage: "arrow.up.right.square")
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(Capsule().fill(Color.white.opacity(0.12)))
                            }
                        }
                        if let onEditSource {
                            Button(action: onEditSource) {
                                Label("Source", systemImage: "pencil")
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(Capsule().fill(Color.white.opacity(0.12)))
                            }.buttonStyle(.plain)
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            if info == nil {
                statusBox
            }

            if let plot = info?.plotText {
                Text(plot)
                    .font(.system(size: 15))
                    .foregroundColor(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let info {
                VStack(spacing: 0) {
                    fact("Director", info.directorText)
                    fact("Cast", info.actorsText)
                    fact("Writer", info.writerText)
                    fact("Seasons", info.seasonsText)
                    fact("Released", info.released.flatMap { $0 == "N/A" ? nil : $0 })
                    fact("Language", info.languageText)
                    fact("Country", info.countryText)
                    fact("Awards", info.awardsText)
                }
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.06)))
            }
        }
    }

    private var chips: some View {
        let values = [info?.ratedText, info?.yearText, info?.runtimeText].compactMap { $0 }
        return HStack(spacing: 6) {
            ForEach(values, id: \.self) { v in
                Text(v)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
            }
        }
    }

    @ViewBuilder
    private var statusBox: some View {
        if !omdb.hasKey {
            VStack(alignment: .leading, spacing: 10) {
                Text("Add a free OMDB API key to show the poster and info for \"\(title)\".")
                    .font(.subheadline).foregroundColor(.white.opacity(0.6))
                Button(action: onSetupKey) {
                    Text("Add API Key")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(Capsule().fill(Color.blue))
                }.buttonStyle(.plain)
            }
        } else if isMissing {
            Text("No OMDB match for \"\(title)\". Use Source to search for the right title or enter an IMDb ID.")
                .font(.subheadline).foregroundColor(.white.opacity(0.6))
        } else if let err = omdb.lastError {
            Text(err).font(.subheadline).foregroundColor(.orange.opacity(0.9))
        } else {
            HStack(spacing: 10) {
                ProgressView().tint(.white)
                Text("Loading info…").font(.subheadline).foregroundColor(.white.opacity(0.6))
            }
        }
    }

    @ViewBuilder
    private func fact(_ label: String, _ value: String?) -> some View {
        if let value {
            VStack(alignment: .leading, spacing: 3) {
                Text(label.uppercased())
                    .font(.system(size: 10, weight: .bold, design: .rounded)).tracking(1.5)
                    .foregroundColor(.white.opacity(0.4))
                Text(value).font(.system(size: 14)).foregroundColor(.white.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }
}

// MARK: - Movie detail sheet

struct MovieDetailSheet: View {
    let movie: Movie
    let onPlay: () -> Void

    @ObservedObject private var omdb = OMDBStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showKey = false
    @State private var showSource = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        AppHeaderTheme.eyebrowText("FILM")
                        Text(omdb.info(for: movie.omdbKey)?.title ?? movie.title)
                            .font(AppHeaderTheme.largeTitleFont)
                            .minimumScaleFactor(0.6)
                            .foregroundColor(.white)
                    }
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Color.white.opacity(0.12)))
                    }.buttonStyle(.plain)
                }

                Button {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onPlay() }
                } label: {
                    Label("Play", systemImage: "play.fill")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white))
                }.buttonStyle(.plain)

                OMDBInfoCard(title: movie.title,
                             info: omdb.info(for: movie.omdbKey),
                             symbol: "film.fill",
                             isMissing: omdb.missing.contains(movie.omdbKey),
                             onSetupKey: { showKey = true },
                             onEditSource: { showSource = true })

                if !movie.detail.isEmpty {
                    Text("File · \(movie.detail)")
                        .font(.caption).foregroundColor(.white.opacity(0.4))
                }
            }
            .padding(20)
            .padding(.top, 8)
        }
        .background { AppHeaderTheme.backgroundView() }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showKey) { OMDBKeySheet() }
        .sheet(isPresented: $showSource) {
            OMDBSourceSheet(key: movie.omdbKey, initialQuery: movie.title, isSeries: false)
        }
        .task(id: omdb.generation) {
            await omdb.load(key: movie.omdbKey, title: movie.title, year: movie.year, isSeries: false)
        }
    }
}

// MARK: - Source picker (search + IMDb ID)

struct OMDBSourceSheet: View {
    let key: String
    let initialQuery: String
    let isSeries: Bool

    @ObservedObject private var omdb = OMDBStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var idText = ""
    @State private var hits: [OMDBStore.SearchHit] = []
    @State private var searching = false
    @State private var message: String?
    @State private var searchTask: Task<Void, Never>?

    private var parsedID: String? { OMDBStore.parseIMDbID(idText) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("IMDb ID or link (tt0944947)", text: $idText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                    Button("Use This ID") {
                        if let id = parsedID { apply(id) }
                    }
                    .disabled(parsedID == nil)
                } header: {
                    Text("IMDb ID")
                } footer: {
                    Text("Paste the ID or the full imdb.com link of the correct title.")
                }

                Section {
                    HStack {
                        TextField("Search \(isSeries ? "TV shows" : "movies")", text: $query)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .onSubmit { runSearch() }
                        if searching { ProgressView() }
                        else {
                            Button { runSearch() } label: { Image(systemName: "magnifyingglass") }
                                .buttonStyle(.borderless)
                        }
                    }
                    if let message {
                        Text(message).font(.subheadline).foregroundColor(.orange)
                    }
                    ForEach(hits) { hit in
                        Button { apply(hit.imdbID) } label: {
                            HStack(spacing: 12) {
                                PosterView(urlString: hit.posterURL, width: 40, height: 58,
                                           symbol: isSeries ? "tv.fill" : "film.fill")
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(hit.title).foregroundColor(.white).lineLimit(2)
                                    Text([hit.year, hit.imdbID].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption).foregroundColor(.white.opacity(0.5))
                                }
                                Spacer()
                                if omdb.overrides[key] == hit.imdbID {
                                    Image(systemName: "checkmark.circle.fill").foregroundColor(.blue)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Search")
                }

                if omdb.hasOverride(key) {
                    Section {
                        Button("Reset to Automatic Match", role: .destructive) {
                            omdb.clearOverride(key: key)
                            dismiss()
                        }
                    } footer: {
                        Text("Currently set to \(omdb.overrides[key] ?? "").")
                    }
                }
            }
            .navigationTitle("Edit Source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .onAppear {
                if query.isEmpty { query = initialQuery }   // onChange triggers the first search
            }
            .onChange(of: query) { _, _ in
                // Live search, debounced.
                searchTask?.cancel()
                searchTask = Task {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard !Task.isCancelled else { return }
                    runSearch()
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func apply(_ id: String) {
        omdb.setOverride(key: key, imdbID: id)
        dismiss()
    }

    private func runSearch() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { hits = []; message = nil; return }
        searching = true
        Task {
            let r = await omdb.search(q, series: isSeries)
            guard q == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            hits = r.hits
            message = r.error ?? (r.hits.isEmpty ? "No results. Try fewer words." : nil)
            searching = false
        }
    }
}

// MARK: - API key sheet

struct OMDBKeySheet: View {
    @ObservedObject private var omdb = OMDBStore.shared
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var tmdb = TMDBStore.shared
    @State private var text = ""
    @State private var tmdbText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("API key", text: $text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                } header: {
                    Text("OMDB API Key")
                } footer: {
                    Text("Used to fetch posters and info. Posters and details are cached on this device.")
                }
                Section {
                    Link("Get a free key at omdbapi.com", destination: URL(string: "https://www.omdbapi.com/apikey.aspx")!)
                }
                if let err = omdb.lastError {
                    Section { Text(err).foregroundColor(.orange) }
                }
                if omdb.hasKey {
                    Section {
                        Button("Remove OMDB Key", role: .destructive) { omdb.setKey(""); text = "" }
                    }
                }

                Section {
                    TextField("API key or Read Access Token", text: $tmdbText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                } header: {
                    Text("TMDB API Key")
                } footer: {
                    Text("Used for episode thumbnails. Accepts the v3 API Key or the v4 Read Access Token.")
                }
                Section {
                    Link("Get a free key at themoviedb.org", destination: URL(string: "https://www.themoviedb.org/settings/api")!)
                }
                if let err = tmdb.lastError {
                    Section { Text(err).foregroundColor(.orange) }
                }
                if tmdb.hasKey {
                    Section {
                        Button("Remove TMDB Key", role: .destructive) { tmdb.setKey(""); tmdbText = "" }
                    }
                }
            }
            .navigationTitle("API Keys")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let o = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !o.isEmpty && o != omdb.apiKey { omdb.setKey(o) }
                        tmdb.setKey(tmdbText)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty
                              && tmdbText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { text = omdb.apiKey; tmdbText = tmdb.apiKey }
        }
        .preferredColorScheme(.dark)
    }
}
