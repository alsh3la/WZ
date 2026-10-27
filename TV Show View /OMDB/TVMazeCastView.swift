//
//  TVMazeCastView.swift
//  Grim
//
//  Cast & Crew sheet (TVMaze) + person detail with "Other Work".
//  Opened from the title page dock (CastCrewButton).
//

import SwiftUI
import UIKit

private struct PersonSelection: Identifiable, Hashable {
    let person: TVMazePerson
    /// "Jon Snow" / "Creator": shown under the name in the detail sheet.
    let role: String?
    var id: Int { person.id }
}

// MARK: - Cast & Crew

struct CastCrewSheet: View {
    let detail: MediaDetail

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var tvmaze = TVMazeStore.shared
    @State private var tab: Tab = .cast
    @State private var selected: PersonSelection?
    @State private var loaded = false

    private enum Tab { case cast, crew }

    private var query: TVMazeQuery { tvmaze.query(showKey: detail.itemID, title: detail.name) }
    private var cast: [TVMazeCastMember] { tvmaze.cast(for: query) }
    private var crew: [TVMazeCrewMember] { tvmaze.crew(for: query) }

    /// Creator first, then executive producers, then the rest A–Z.
    private var crewGroups: [(type: String, members: [TVMazeCrewMember])] {
        let grouped = Dictionary(grouping: crew, by: \.type)
        func rank(_ t: String) -> Int {
            switch t.lowercased() {
            case "creator": return 0
            case "developer": return 1
            case "executive producer": return 2
            default: return 3
            }
        }
        return grouped
            .sorted { (rank($0.key), $0.key) < (rank($1.key), $1.key) }
            .map { ($0.key, $0.value) }
    }

    var body: some View {
        ZStack {
            AppHeaderTheme.backgroundView()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    HStack(spacing: 8) {
                        ChipButton(title: cast.isEmpty ? "Cast" : "Cast · \(cast.count)", isSelected: tab == .cast) { tab = .cast }
                        ChipButton(title: crew.isEmpty ? "Crew" : "Crew · \(crew.count)", isSelected: tab == .crew) { tab = .crew }
                        Spacer(minLength: 0)
                    }
                    content
                    Text("Data from TVMaze.com")
                        .font(.system(size: 11))
                        .foregroundColor(BS.tertiary)
                        .padding(.horizontal, 4)
                }
                .padding(16)
            }
            .scrollIndicators(.hidden)
        }
        .preferredColorScheme(.dark)
        .task(id: tvmaze.generation) {
            await tvmaze.load(query, withEpisodes: false)
            loaded = true
        }
        .sheet(item: $selected) { sel in
            PersonDetailSheet(person: sel.person, role: sel.role, currentShowID: tvmaze.showID(for: query))
        }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                AppHeaderTheme.eyebrowText("CAST & CREW")
                Text(detail.name)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(2)
            }
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(BS.secondary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(BS.cardFill))
                    .overlay(Circle().stroke(BS.cardStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var content: some View {
        if !tvmaze.isEnabled {
            BSEmpty(symbol: "person.2.slash", text: "TVMaze is off. Turn it on in Discover › API Keys.")
        } else if !loaded && cast.isEmpty && crew.isEmpty {
            ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 30)
        } else if tvmaze.show(for: query) == nil {
            BSEmpty(symbol: "person.2", text: "No TVMaze match for this title. Match it in Customizer › TVMaze.")
        } else {
            switch tab {
            case .cast: castList
            case .crew: crewList
            }
        }
    }

    private var castList: some View {
        Group {
            if cast.isEmpty {
                BSEmpty(symbol: "person.2", text: "No cast listed.")
            } else {
                BSCard {
                    ForEach(Array(cast.enumerated()), id: \.element.id) { index, member in
                        if index > 0 { BSDivider() }
                        Button {
                            selected = PersonSelection(person: member.person, role: member.character.name)
                        } label: { castRow(member) }
                        .buttonStyle(BSRowButtonStyle())
                    }
                }
            }
        }
    }

    private func castRow(_ m: TVMazeCastMember) -> some View {
        HStack(spacing: 12) {
            avatar(m.person.photoURL, m.person.name, size: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text(m.person.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(m.character.name)
                        .font(.system(size: 12))
                        .foregroundColor(BS.tertiary)
                        .lineLimit(1)
                    if m.isVoice { badge("VOICE") }
                    if m.selfRole == true { badge("SELF") }
                }
            }
            Spacer(minLength: 8)
            avatar(m.character.imageURL, m.character.name, size: 52)
        }
        .padding(12)
        .contentShape(Rectangle())
    }

    private var crewList: some View {
        VStack(alignment: .leading, spacing: 16) {
            if crew.isEmpty {
                BSEmpty(symbol: "person.2", text: "No crew listed.")
            }
            ForEach(crewGroups, id: \.type) { group in
                VStack(alignment: .leading, spacing: 8) {
                    Text(group.type.uppercased())
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(1.2)
                        .foregroundColor(BS.tertiary)
                        .padding(.horizontal, 4)
                    BSCard {
                        ForEach(Array(group.members.enumerated()), id: \.element.id) { index, member in
                            if index > 0 { BSDivider() }
                            Button {
                                selected = PersonSelection(person: member.person, role: member.type)
                            } label: { crewRow(member) }
                            .buttonStyle(BSRowButtonStyle())
                        }
                    }
                }
            }
        }
    }

    private func crewRow(_ m: TVMazeCrewMember) -> some View {
        HStack(spacing: 12) {
            avatar(m.person.photoURL, m.person.name, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(m.person.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                if let c = m.person.country?.name {
                    Text(c).font(.system(size: 12)).foregroundColor(BS.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(BS.tertiary)
        }
        .padding(12)
        .contentShape(Rectangle())
    }

    private func avatar(_ url: URL?, _ name: String, size: CGFloat) -> some View {
        PosterImage(url: url, title: name)
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().stroke(BS.cardStroke, lineWidth: 1))
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .heavy, design: .rounded))
            .tracking(0.6)
            .foregroundColor(.black)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(BS.link))
    }
}

// MARK: - Person

struct PersonDetailSheet: View {
    let person: TVMazePerson
    let role: String?
    /// Hidden from "Other Work" (it's the show we came from).
    let currentShowID: Int?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @ObservedObject private var tvmaze = TVMazeStore.shared
    @State private var credits: [TVMazeCastCredit] = []
    @State private var loadingCredits = true

    private static func formatDay(_ s: String?) -> String? {
        guard let d = TVMazeDates.day(s) else { return nil }
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return d.formatted(style)
    }

    private let creditColumns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 14, alignment: .top)]

    private static func imdbURL(_ show: TVMazeShow) -> URL? {
        show.imdbID.flatMap { URL(string: "https://www.imdb.com/title/\($0)/") }
    }

    /// Only the fields TVMaze actually has.
    private var facts: [(String, String)] {
        let pairs: [(String, String?)] = [
            ("Country", person.country?.name),
            ("Born", Self.formatDay(person.birthday)),
            ("Died", Self.formatDay(person.deathday)),
            ("Gender", person.gender),
        ]
        return pairs.compactMap { pair in pair.1.map { (pair.0, $0) } }
    }

    private var otherWork: [TVMazeShow] {
        var seen = Set<Int>()
        return credits.compactMap(\.show)
            .filter { $0.id != currentShowID && seen.insert($0.id).inserted }
            .sorted { ($0.premiereYear ?? 0) > ($1.premiereYear ?? 0) }
    }

    var body: some View {
        ZStack {
            AppHeaderTheme.backgroundView()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    topBar
                    hero
                    if !facts.isEmpty { factsCard }
                    otherWorkSection
                    Text("Data from TVMaze.com")
                        .font(.system(size: 11))
                        .foregroundColor(BS.tertiary)
                        .padding(.horizontal, 4)
                }
                .padding(16)
            }
            .scrollIndicators(.hidden)
        }
        .preferredColorScheme(.dark)
        .task {
            credits = await tvmaze.credits(personID: person.id)
            loadingCredits = false
        }
    }

    private var topBar: some View {
        HStack {
            AppHeaderTheme.eyebrowText("PERSON")
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(BS.secondary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(BS.cardFill))
                    .overlay(Circle().stroke(BS.cardStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    private var hero: some View {
        HStack(spacing: 16) {
            PosterImage(url: person.photoOriginalURL, title: person.name)
                .frame(width: 130, height: 190)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
            VStack(alignment: .leading, spacing: 6) {
                Text(person.name)
                    .font(.system(size: 24, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(3)
                if let role, !role.isEmpty {
                    Text(role).font(.system(size: 13, weight: .medium)).foregroundColor(BS.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var factsCard: some View {
        BSCard {
            ForEach(Array(facts.enumerated()), id: \.offset) { index, f in
                if index > 0 { BSDivider() }
                HStack {
                    Text(f.0.uppercased())
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(1.2)
                        .foregroundColor(BS.tertiary)
                    Spacer()
                    Text(f.1).font(.system(size: 14)).foregroundColor(.white)
                }
                .padding(12)
            }
        }
    }

    @ViewBuilder private var otherWorkSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("OTHER WORK")
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.2)
                .foregroundColor(BS.tertiary)
                .padding(.horizontal, 4)
            if loadingCredits {
                ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 10)
            } else if otherWork.isEmpty {
                Text("No other shows listed.")
                    .font(.system(size: 13))
                    .foregroundColor(BS.tertiary)
                    .padding(.horizontal, 4)
            } else {
                LazyVGrid(columns: creditColumns, spacing: 18) {
                    ForEach(otherWork) { show in creditCard(show) }
                }
            }
        }
    }

    private func creditCard(_ show: TVMazeShow) -> some View {
        let flags = credits.first { $0.show?.id == show.id }
        let imdb = Self.imdbURL(show)
        return VStack(alignment: .leading, spacing: 8) {
            PosterImage(url: show.posterURL, title: show.name)
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 4) {
                        if flags?.voice == true { tag("VOICE") }
                        if flags?.selfRole == true { tag("SELF") }
                    }
                    .padding(8)
                }
                .overlay(alignment: .topTrailing) {
                    if let r = show.ratingValue {
                        HStack(spacing: 3) {
                            Image(systemName: "star.fill").font(.system(size: 9)).foregroundColor(.yellow)
                            Text(String(format: "%.1f", r)).font(.system(size: 11, weight: .bold)).foregroundColor(.white)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.black.opacity(0.65)))
                        .padding(8)
                    }
                }
            Text(show.name)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            let sub = [show.premiereYear.map(String.init), show.broadcaster].compactMap { $0 }.joined(separator: " · ")
            if !sub.isEmpty {
                Text(sub).font(.system(size: 12)).foregroundColor(BS.tertiary).lineLimit(1)
            }
            if let imdb {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    openURL(imdb)
                } label: {
                    Label("Open in IMDb", systemImage: "arrow.up.right.square")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)
            }
        }
        .contextMenu {
            if let imdb { Button { openURL(imdb) } label: { Label("Open in IMDb", systemImage: "arrow.up.right.square") } }
            if let u = show.url.flatMap({ URL(string: $0) }) {
                Button { openURL(u) } label: { Label("Open on TVMaze", systemImage: "tv") }
            }
        }
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .heavy, design: .rounded))
            .foregroundColor(.black)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(BS.link))
    }
}
