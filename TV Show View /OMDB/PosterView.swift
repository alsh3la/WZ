//
//  PosterView.swift
//  Grim
//
//  Created by rs on 13/10/2026.
//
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
    @State private var plotExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                PosterView(urlString: info?.posterURL, width: 118, height: 174, symbol: symbol)
                    .shadow(color: .black.opacity(0.45), radius: 14, y: 8)
                VStack(alignment: .leading, spacing: 10) {
                    chips
                    if let r = info?.ratingText {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Image(systemName: "star.fill").foregroundColor(.yellow)
                                Text(r).font(.system(size: 22, weight: .bold, design: .rounded)).foregroundColor(.white)
                                Text("/ 10").font(.caption).foregroundColor(.white.opacity(0.45))
                            }
                            if let v = info?.votesText {
                                Text("\(v) votes on IMDb").font(.caption).foregroundColor(.white.opacity(0.45))
                            }
                        }
                    }
                    actions
                }
                Spacer(minLength: 0)
            }

            genres

            if info == nil {
                statusBox
            }

            plot

            facts
        }
    }

    // MARK: Pieces

    private var chips: some View {
        let values = [info?.ratedText, info?.yearText, info?.runtimeText].compactMap { $0 }
        return HStack(spacing: 6) {
            ForEach(values, id: \.self) { v in
                Text(v)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.9))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
            }
        }
    }

    private var actions: some View {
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
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var genres: some View {
        let list = (info?.genreText ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if !list.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(list, id: \.self) { g in
                        Text(g)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundColor(MediaStyle.soft)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Capsule().fill(MediaStyle.accent.opacity(0.18)))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var plot: some View {
        if let plot = info?.plotText {
            VStack(alignment: .leading, spacing: 6) {
                Text(plot)
                    .font(.system(size: 15))
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(plotExpanded ? nil : 4)
                    .fixedSize(horizontal: false, vertical: true)
                if plot.count > 180 {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { plotExpanded.toggle() }
                    } label: {
                        Text(plotExpanded ? "Less" : "More")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundColor(MediaStyle.soft)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var facts: some View {
        let released: String? = info?.released.flatMap { $0 == "N/A" ? nil : $0 }
        let pairs: [(String, String?)] = [
            ("Director", info?.directorText),
            ("Cast", info?.actorsText),
            ("Writer", info?.writerText),
            ("Seasons", info?.seasonsText),
            ("Released", released),
            ("Language", info?.languageText),
            ("Country", info?.countryText),
            ("Awards", info?.awardsText)
        ]
        let rows: [(String, String)] = pairs.compactMap { pair in
            pair.1.map { (pair.0, $0) }
        }

        if !rows.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    fact(row.0, row.1)
                    if index < rows.count - 1 {
                        Color.white.opacity(0.06).frame(height: 0.5).padding(.leading, 14)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(MediaStyle.card))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(MediaStyle.stroke, lineWidth: 0.5))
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
                        .background(Capsule().fill(MediaStyle.accent))
                }
                .buttonStyle(.plain)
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

    private func fact(_ label: String, _ value: String) -> some View {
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

// MARK: - Movie detail sheet

struct MovieDetailSheet: View {
    let movie: Movie
    let onPlay: () -> Void

    @ObservedObject private var omdb = OMDBStore.shared
    @ObservedObject private var progress = PlaybackProgressStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showKey = false
    @State private var showSource = false

    private var info: OMDBInfo? { omdb.info(for: movie.omdbKey) }

    private func playAndDismiss(fromStart: Bool = false) {
        if fromStart { progress.resetProgress(movie.url) }
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onPlay() }
    }

    var body: some View {
        let p = progress.progress(for: movie.url)
        let watched = progress.isWatched(movie.url)

        return ZStack(alignment: .top) {
            AppHeaderTheme.backgroundView()
            MediaBackdrop(urlString: info?.posterURL)
                .ignoresSafeArea(edges: .top)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 6) {
                            AppHeaderTheme.eyebrowText("FILM")
                            Text(info?.title ?? movie.title)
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
                        }
                        .buttonStyle(.plain)
                    }

                    Button { playAndDismiss() } label: {
                        VStack(spacing: 8) {
                            Label(p > 0 ? "Resume" : (watched ? "Watch Again" : "Play"), systemImage: "play.fill")
                                .font(.system(size: 17, weight: .bold, design: .rounded))
                            if p > 0 {
                                MediaProgressBar(value: p, height: 3)
                                    .padding(.horizontal, 6)
                            }
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(LinearGradient(colors: [MediaStyle.accent, MediaStyle.accent.opacity(0.7)],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                        )
                    }
                    .buttonStyle(MediaPressStyle())

                    HStack(spacing: 10) {
                        if p > 0 {
                            secondaryButton("Start Over", "arrow.counterclockwise") { playAndDismiss(fromStart: true) }
                        }
                        secondaryButton(watched ? "Unwatched" : "Watched", watched ? "eye.slash" : "eye") {
                            if watched { progress.setWatched([movie.url], false) } else { progress.markWatched(movie.url) }
                        }
                    }

                    OMDBInfoCard(title: movie.title,
                                 info: info,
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
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showKey) { OMDBKeySheet() }
        .sheet(isPresented: $showSource) {
            OMDBSourceSheet(key: movie.omdbKey, initialQuery: movie.title, isSeries: false)
        }
        .task(id: omdb.generation) {
            await omdb.load(key: movie.omdbKey, title: movie.title, year: movie.year, isSeries: false)
        }
    }

    private func secondaryButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.1)))
        }
        .buttonStyle(MediaPressStyle())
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
                                    Image(systemName: "checkmark.circle.fill").foregroundColor(MediaStyle.accent)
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
    @ObservedObject private var tvmaze = TVMazeStore.shared
    @State private var text = ""
    @State private var tmdbText = ""
    @AppStorage(IntroSkip.dbKey) private var useIntroTimestamps = true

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

                Section {
                    Toggle("Use TVMaze", isOn: Binding(get: { tvmaze.isEnabled }, set: { tvmaze.setEnabled($0) }))
                    if tvmaze.isEnabled {
                        Button("Clear TVMaze Cache") { Task { await tvmaze.clearCache() } }
                    }
                } header: {
                    Text("TVMaze")
                } footer: {
                    Text("No key needed. Adds episode release dates, ratings, cast and crew for TV shows. Data from TVMaze.com.")
                }
                Section {
                    Link("About the TVMaze API", destination: URL(string: "https://www.tvmaze.com/api")!)
                }
                if let err = tvmaze.lastError {
                    Section { Text(err).foregroundColor(.orange) }
                }

                Section {
                    Toggle("Use online skip timestamps", isOn: $useIntroTimestamps)
                } header: {
                    Text("Skip Intro")
                } footer: {
                    Text("No key needed. Intro timestamps are crowdsourced and looked up by IMDb id: SkipDB first, then IntroDB. Without a match, the manual Skip Intro button is used.")
                }
                Section {
                    Link(destination: URL(string: "https://skipdb.tv")!) {
                        creditRow("SkipDB", "skipdb.tv · open, crowdsourced skip timestamps")
                    }
                    Link(destination: URL(string: "https://introdb.app")!) {
                        creditRow("IntroDB", "introdb.app · crowdsourced TV intro timestamps")
                    }
                    Link("SkipDB data licence (ODbL 1.0 + reciprocity)", destination: URL(string: "https://skipdb.tv/license")!)
                } header: {
                    Text("Credits")
                } footer: {
                    Text("Skip timestamps are provided by SkipDB and IntroDB and their contributors. Not endorsed by either service.")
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

    private func creditRow(_ name: String, _ detail: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).foregroundColor(.primary)
                Text(detail).font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            Image(systemName: "arrow.up.right.square").foregroundColor(.secondary)
        }
    }
}
