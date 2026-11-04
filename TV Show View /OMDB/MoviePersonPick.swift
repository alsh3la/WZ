//
//  MoviePersonPick.swift
//  Grim
//
//  Created by rs on 03/11/2026.
//


//
//  MovieCastView.swift
//  Grim
//
//  Cast & Crew sheet for MOVIES (TMDB) + person detail with "Other Work".
//  Series keep using CastCrewSheet (TVMaze). Opened from the same dock button.
//  Needs the TMDB key (Discover › API Keys).
//

import SwiftUI
import UIKit

private struct MoviePersonPick: Identifiable, Hashable {
    let personID: Int
    let name: String
    let photoURL: URL?
    /// "Character" / "Director": shown under the name.
    let role: String?
    var id: Int { personID }
}

// MARK: - Cast & Crew

struct MovieCastCrewSheet: View {
    let detail: MediaDetail
    let imdbID: String?

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var tmdb = TMDBStore.shared
    @State private var tab: Tab = .cast
    @State private var cast: [TMDBStore.CastHit] = []
    @State private var crew: [TMDBStore.CrewHit] = []
    @State private var loaded = false
    @State private var message: String?
    @State private var selected: MoviePersonPick?

    private enum Tab { case cast, crew }

    private var year: String? {
        guard let r = detail.releaseInfo, r.count >= 4 else { return nil }
        let y = String(r.prefix(4))
        return y.allSatisfy(\.isNumber) ? y : nil
    }

    private var crewGroups: [(job: String, members: [TMDBStore.CrewHit])] {
        var order: [String] = []
        var map: [String: [TMDBStore.CrewHit]] = [:]
        for m in crew {
            if map[m.job] == nil { order.append(m.job) }
            map[m.job, default: []].append(m)
        }
        return order.map { ($0, map[$0] ?? []) }   // crew is already sorted by importance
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
                    Text("This product uses the TMDB API but is not endorsed or certified by TMDB.")
                        .font(.system(size: 11))
                        .foregroundColor(BS.tertiary)
                        .padding(.horizontal, 4)
                }
                .padding(16)
            }
            .scrollIndicators(.hidden)
        }
        .preferredColorScheme(.dark)
        .task(id: tmdb.generation) { await load() }
        .sheet(item: $selected) { pick in
            MoviePersonSheet(pick: pick, currentTitle: detail.name)
        }
    }

    private func load() async {
        guard tmdb.hasKey else { loaded = true; return }
        loaded = false
        message = nil
        let r = await tmdb.movieCredits(showKey: detail.itemID, title: detail.name, imdbID: imdbID, year: year)
        guard !Task.isCancelled else { return }
        cast = r.cast
        crew = r.crew
        message = r.error
        loaded = true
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
            closeButton { dismiss() }
        }
    }

    @ViewBuilder private var content: some View {
        if !tmdb.hasKey {
            BSEmpty(symbol: "person.2.slash", text: "Add your TMDB key in Discover › API Keys to see the cast and crew.")
        } else if !loaded {
            ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 30)
        } else if cast.isEmpty && crew.isEmpty {
            BSEmpty(symbol: "person.2", text: message ?? "No cast listed.")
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
                            selected = MoviePersonPick(personID: member.personID, name: member.name,
                                                       photoURL: member.photoURL,
                                                       role: member.character.isEmpty ? nil : member.character)
                        } label: { castRow(member) }
                        .buttonStyle(BSRowButtonStyle())
                    }
                }
            }
        }
    }

    private func castRow(_ m: TMDBStore.CastHit) -> some View {
        HStack(spacing: 12) {
            avatar(m.photoURL, m.name, size: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text(m.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                if !m.character.isEmpty {
                    Text(m.character)
                        .font(.system(size: 12))
                        .foregroundColor(BS.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(BS.tertiary)
        }
        .padding(12)
        .contentShape(Rectangle())
    }

    private var crewList: some View {
        VStack(alignment: .leading, spacing: 16) {
            if crew.isEmpty { BSEmpty(symbol: "person.2", text: "No crew listed.") }
            ForEach(crewGroups, id: \.job) { group in
                VStack(alignment: .leading, spacing: 8) {
                    Text(group.job.uppercased())
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(1.2)
                        .foregroundColor(BS.tertiary)
                        .padding(.horizontal, 4)
                    BSCard {
                        ForEach(Array(group.members.enumerated()), id: \.element.id) { index, member in
                            if index > 0 { BSDivider() }
                            Button {
                                selected = MoviePersonPick(personID: member.personID, name: member.name,
                                                           photoURL: member.photoURL, role: member.job)
                            } label: { crewRow(member) }
                            .buttonStyle(BSRowButtonStyle())
                        }
                    }
                }
            }
        }
    }

    private func crewRow(_ m: TMDBStore.CrewHit) -> some View {
        HStack(spacing: 12) {
            avatar(m.photoURL, m.name, size: 46)
            Text(m.name)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(1)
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
}

private func closeButton(_ action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: "xmark")
            .font(.system(size: 14, weight: .bold))
            .foregroundColor(BS.secondary)
            .frame(width: 36, height: 36)
            .background(Circle().fill(BS.cardFill))
            .overlay(Circle().stroke(BS.cardStroke, lineWidth: 1))
    }
    .buttonStyle(.plain)
}

// MARK: - Person

private struct MoviePersonSheet: View {
    let pick: MoviePersonPick
    /// Hidden from "Other Work" (it's the movie we came from).
    let currentTitle: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @ObservedObject private var tmdb = TMDBStore.shared
    @State private var info: TMDBStore.PersonInfo?
    @State private var works: [TMDBStore.WorkHit] = []
    @State private var loading = true
    @State private var bioExpanded = false

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 14, alignment: .top)]

    private static func formatDay(_ s: String?) -> String? {
        guard let d = TVMazeDates.day(s) else { return nil }
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return d.formatted(style)
    }

    private var facts: [(String, String)] {
        let pairs: [(String, String?)] = [
            ("Born", Self.formatDay(info?.birthday)),
            ("Died", Self.formatDay(info?.deathday)),
            ("Birthplace", info?.place),
            ("Gender", info?.gender),
        ]
        return pairs.compactMap { pair in pair.1.map { (pair.0, $0) } }
    }

    private var otherWork: [TMDBStore.WorkHit] {
        works.filter { !($0.mediaType == "movie" && $0.title.caseInsensitiveCompare(currentTitle) == .orderedSame) }
    }

    var body: some View {
        ZStack {
            AppHeaderTheme.backgroundView()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        AppHeaderTheme.eyebrowText("PERSON")
                        Spacer()
                        closeButton { dismiss() }
                    }
                    hero
                    if !facts.isEmpty { factsCard }
                    if let bio = info?.biography { biography(bio) }
                    otherWorkSection
                    Text("This product uses the TMDB API but is not endorsed or certified by TMDB.")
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
            let r = await tmdb.person(id: pick.personID)
            info = r.info
            works = r.works
            loading = false
        }
    }

    private var hero: some View {
        HStack(spacing: 16) {
            PosterImage(url: info?.photoURL ?? pick.photoURL, title: pick.name)
                .frame(width: 130, height: 190)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
            VStack(alignment: .leading, spacing: 6) {
                Text(pick.name)
                    .font(.system(size: 24, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(3)
                if let role = pick.role, !role.isEmpty {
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
                HStack(alignment: .top) {
                    Text(f.0.uppercased())
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(1.2)
                        .foregroundColor(BS.tertiary)
                    Spacer(minLength: 12)
                    Text(f.1).font(.system(size: 14)).foregroundColor(.white).multilineTextAlignment(.trailing)
                }
                .padding(12)
            }
        }
    }

    private func biography(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(.system(size: 14))
                .foregroundColor(BS.secondary)
                .lineSpacing(3)
                .lineLimit(bioExpanded ? nil : 5)
                .fixedSize(horizontal: false, vertical: true)
            if text.count > 280 {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { bioExpanded.toggle() }
                } label: {
                    Text(bioExpanded ? "Less" : "More")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundColor(BS.link)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder private var otherWorkSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("OTHER WORK")
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.2)
                .foregroundColor(BS.tertiary)
                .padding(.horizontal, 4)
            if loading {
                ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 10)
            } else if otherWork.isEmpty {
                Text("No other titles listed.")
                    .font(.system(size: 13))
                    .foregroundColor(BS.tertiary)
                    .padding(.horizontal, 4)
            } else {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(otherWork) { work in workCard(work) }
                }
            }
        }
    }

    private func workCard(_ w: TMDBStore.WorkHit) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PosterImage(url: w.posterURL, title: w.title)
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
                .overlay(alignment: .topLeading) {
                    if w.mediaType == "tv" {
                        Text("TV")
                            .font(.system(size: 9, weight: .heavy, design: .rounded))
                            .foregroundColor(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(BS.link))
                            .padding(8)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if let r = w.rating {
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
            Text(w.title)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            let sub = [w.year, w.role].compactMap { $0 }.joined(separator: " · ")
            if !sub.isEmpty {
                Text(sub).font(.system(size: 12)).foregroundColor(BS.tertiary).lineLimit(1)
            }
        }
        .contextMenu {
            if let u = w.pageURL {
                Button { openURL(u) } label: { Label("Open on TMDB", systemImage: "arrow.up.right.square") }
            }
        }
    }
}