//
//  GitHubRepoSummary.swift
//  Grim
//
//  Created by rs on 22/11/2026.
//


//
//  GitHubUploaderView+Repos.swift
//  Grim
//
//  GitHub tool: Repositories picker. Lists every repository the active account's token can see
//  (GET /user/repos: owned, collaborator and organization repos, private included when the token
//  allows), newest push first. Search, All / Mine / Private filter, pull to refresh.
//  Tap a repository (or long-press it) to use it as the Primary or Secondary repository; the
//  slot keeps its release tag. The list is kept until you switch account.
//

import SwiftUI

// MARK: - Model

nonisolated struct GitHubRepoSummary: Identifiable, Hashable, Sendable {
    let id: Int
    let owner: String
    let name: String
    let fullName: String
    let description: String
    let isPrivate: Bool
    let isFork: Bool
    let isArchived: Bool
    let language: String?
    let stars: Int
    let defaultBranch: String
    let pushedAt: Date?
    let htmlURL: String
}

nonisolated enum GitHubRepoFilter: String, CaseIterable, Identifiable, Sendable {
    case all, mine, privateOnly
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all:         return "All"
        case .mine:        return "Mine"
        case .privateOnly: return "Private"
        }
    }
}

extension GitHubUploaderView {

    // MARK: - State helpers

    var filteredRepos: [GitHubRepoSummary] {
        let q = repoQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let login = accountStore.active?.login ?? ""
        return repoList.filter { r in
            switch repoFilter {
            case .all:         break
            case .mine:        if r.owner.caseInsensitiveCompare(login) != .orderedSame { return false }
            case .privateOnly: if !r.isPrivate { return false }
            }
            return q.isEmpty
                || r.fullName.localizedCaseInsensitiveContains(q)
                || r.description.localizedCaseInsensitiveContains(q)
                || (r.language?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    /// "Primary" / "Secondary" when the repository is already in use.
    func repoSlotLabel(_ r: GitHubRepoSummary) -> String? {
        func same(_ owner: String, _ repo: String) -> Bool {
            r.fullName.caseInsensitiveCompare("\(owner)/\(repo)") == .orderedSame
        }
        if same(settings.owner, settings.repo) { return "Primary" }
        if settings.hasSecondary && same(settings.secondaryOwner, settings.secondaryRepo) { return "Secondary" }
        return nil
    }

    func openRepoPicker() {
        repoQuery = ""
        isPickingRepo = true
    }

    /// Sets the picked repository on a slot (0 = Primary, 1 = Secondary). The slot's tag is kept.
    func useRepo(_ r: GitHubRepoSummary, slot: Int) {
        withAnimation(.snappy) {
            if slot == 0 {
                settings.owner = r.owner
                settings.repo = r.name
                if settings.tagName.isEmpty { settings.tagName = "v1.0.0" }
            } else {
                settings.secondaryOwner = r.owner
                settings.secondaryRepo = r.name
                if settings.secondaryTagName.isEmpty { settings.secondaryTagName = "v1.0.0" }
            }
            if slot == settings.activeSlot {
                releases = []; releasesPhase = .idle; expandedIDs = []; phase = .idle
            }
        }
        saveSettingsQuiet()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        repoChoice = nil
        isPickingRepo = false
    }

    // MARK: - Sheet

    var repoPickerSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Picker("Filter", selection: $repoFilter.animation(.snappy)) {
                        ForEach(GitHubRepoFilter.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    repoListContent
                }
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await fetchRepos() }
            .searchable(text: $repoQuery, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Search repositories")
            .menuScreenBackground(image: nil)
            .navigationTitle("Repositories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { isPickingRepo = false }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await fetchRepos() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(repoListPhase == .loading)
                    .accessibilityLabel("Refresh")
                }
            }
            .confirmationDialog(repoChoice?.fullName ?? "",
                                isPresented: Binding(get: { repoChoice != nil },
                                                     set: { if !$0 { repoChoice = nil } }),
                                titleVisibility: .visible, presenting: repoChoice) { r in
                Button("Use as Primary") { useRepo(r, slot: 0) }
                Button(settings.hasSecondary ? "Use as Secondary" : "Add as Secondary") { useRepo(r, slot: 1) }
                Button("Cancel", role: .cancel) { repoChoice = nil }
            } message: { r in
                Text(repoChoiceMessage(r))
            }
            .task {
                if repoList.isEmpty && repoListPhase != .loading { await fetchRepos() }
            }
        }
        .tint(tokens.colors.accent)
        .preferredColorScheme(.dark)
    }

    private func repoChoiceMessage(_ r: GitHubRepoSummary) -> String {
        var parts: [String] = []
        if let slot = repoSlotLabel(r) { parts.append("Already your \(slot.lowercased()) repository.") }
        parts.append("Primary uses tag \(settings.tagName.isEmpty ? "v1.0.0" : settings.tagName); secondary uses \(settings.secondaryTagName.isEmpty ? "v1.0.0" : settings.secondaryTagName). Change tags in Repository Settings.")
        return parts.joined(separator: " ")
    }

    @ViewBuilder
    var repoListContent: some View {
        let shown = filteredRepos
        if repoListPhase == .loading && repoList.isEmpty {
            VStack(spacing: 8) {
                ForEach(0..<6, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(tokens.colors.divider.opacity(0.5))
                        .frame(height: 74)
                }
            }
            .transition(.opacity)
        } else if case .failure(let msg) = repoListPhase, repoList.isEmpty {
            statusRow(icon: "xmark.circle.fill", color: tokens.colors.destructive, text: msg)
            Button { Task { await fetchRepos() } } label: {
                actionLabel("Try Again", icon: "arrow.clockwise", kind: .secondary)
            }
            .buttonStyle(GitHubPressStyle())
        } else if shown.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 26, weight: .light))
                    .foregroundColor(tokens.colors.textSecondary)
                Text(repoList.isEmpty ? "No repositories" : "No matches")
                    .font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                if repoList.isEmpty {
                    caption("This token can't see any repositories. Classic tokens need the “repo” scope for private ones.")
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
        } else {
            caption("\(shown.count) of \(repoList.count) repositories · tap one to use it")
            LazyVStack(spacing: 8) {
                ForEach(shown) { r in
                    repoRow(r)
                        .transition(.opacity)
                }
            }
            if case .failure(let msg) = repoListPhase {
                statusRow(icon: "exclamationmark.triangle.fill", color: tokens.colors.destructive,
                          text: "Couldn't refresh: \(msg)")
            }
        }
    }

    func repoRow(_ r: GitHubRepoSummary) -> some View {
        let slot = repoSlotLabel(r)
        return Button { repoChoice = r } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: r.isPrivate ? "lock" : (r.isFork ? "arrow.triangle.branch" : "book.closed"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(tokens.colors.textSecondary)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: tokens.radii.iconBadge, style: .continuous)
                        .fill(tokens.colors.divider.opacity(0.7)))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(r.name)
                            .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                            .foregroundColor(tokens.colors.textPrimary)
                            .lineLimit(1).truncationMode(.middle)
                        if let slot { badge(slot, tokens.colors.accents.teal) }
                    }
                    Text(r.owner)
                        .font(.system(size: 12))
                        .foregroundColor(tokens.colors.textSecondary)
                        .lineLimit(1)
                    if !r.description.isEmpty {
                        Text(r.description)
                            .font(.system(size: 12))
                            .foregroundColor(tokens.colors.textSecondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    HStack(spacing: 6) {
                        if r.isPrivate  { badge("Private", tokens.colors.accents.amber) }
                        if r.isFork     { badge("Fork", tokens.colors.accents.blue) }
                        if r.isArchived { badge("Archived", tokens.colors.accents.coral) }
                        repoMeta(r)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: slot == nil ? "plus.circle" : "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundColor(slot == nil ? tokens.colors.chevron : tokens.colors.textPrimary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tokens.colors.groupBackground))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(tokens.colors.divider, lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(GitHubPressStyle())
        .accessibilityLabel("\(r.fullName)\(r.isPrivate ? ", private" : "")\(slot.map { ", \($0)" } ?? "")")
        .accessibilityHint("Use this repository")
        .contextMenu {
            Button { useRepo(r, slot: 0) } label: { Label("Use as Primary", systemImage: "1.circle") }
            Button { useRepo(r, slot: 1) } label: { Label("Use as Secondary", systemImage: "2.circle") }
            Divider()
            Button { UIPasteboard.general.string = r.fullName } label: {
                Label("Copy Name", systemImage: "doc.on.doc")
            }
            if let url = URL(string: r.htmlURL) {
                Link(destination: url) { Label("View on GitHub", systemImage: "safari") }
            }
        }
    }

    private func repoMeta(_ r: GitHubRepoSummary) -> some View {
        var bits: [String] = []
        if let lang = r.language, !lang.isEmpty { bits.append(lang) }
        if r.stars > 0 { bits.append("★ \(r.stars)") }
        if let pushed = r.pushedAt { bits.append(relativeLabel(pushed)) }
        return Text(bits.joined(separator: " · "))
            .font(.system(size: 11))
            .foregroundColor(tokens.colors.textSecondary)
            .lineLimit(1)
    }

    // MARK: - API

    func fetchRepos() async {
        let savedToken = token
        guard !savedToken.isEmpty else { return }
        withAnimation(.snappy) { repoListPhase = .loading }
        do {
            let list = try await Self.loadAllRepos(token: savedToken)
            guard savedToken == token else { return }   // account switched meanwhile
            withAnimation(.snappy) {
                repoList = list
                repoListPhase = .loaded
            }
        } catch {
            guard savedToken == token else { return }
            let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            withAnimation(.snappy) { repoListPhase = .failure(msg) }
        }
    }

    /// Every repository the token can see, newest push first (100 per page, up to 1,000).
    nonisolated static func loadAllRepos(token: String) async throws -> [GitHubRepoSummary] {
        var all: [GitHubRepoSummary] = []
        let iso = ISO8601DateFormatter()
        for page in 1...10 {
            guard let url = URL(string:
                "https://api.github.com/user/repos?per_page=100&page=\(page)&sort=pushed&affiliation=owner,collaborator,organization_member")
            else { throw GitHubAccountError.unreadable }
            var req = URLRequest(url: url)
            req.setValue("Bearer \(token)",             forHTTPHeaderField: "Authorization")
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("2022-11-28",                  forHTTPHeaderField: "X-GitHub-Api-Version")
            req.cachePolicy = .reloadIgnoringLocalCacheData

            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw GitHubAccountError.unreadable }
            guard http.statusCode == 200 else {
                if http.statusCode == 401 { throw GitHubAccountError.invalidToken }
                let message = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["message"] as? String
                throw GitHubAccountError.http(http.statusCode, message)
            }
            guard let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
                throw GitHubAccountError.unreadable
            }
            all += array.compactMap { o -> GitHubRepoSummary? in
                guard let id = o["id"] as? Int,
                      let name = o["name"] as? String,
                      let fullName = o["full_name"] as? String,
                      let owner = (o["owner"] as? [String: Any])?["login"] as? String else { return nil }
                return GitHubRepoSummary(
                    id: id, owner: owner, name: name, fullName: fullName,
                    description: o["description"] as? String ?? "",
                    isPrivate: o["private"] as? Bool ?? false,
                    isFork: o["fork"] as? Bool ?? false,
                    isArchived: o["archived"] as? Bool ?? false,
                    language: o["language"] as? String,
                    stars: o["stargazers_count"] as? Int ?? 0,
                    defaultBranch: o["default_branch"] as? String ?? "main",
                    pushedAt: (o["pushed_at"] as? String).flatMap { iso.date(from: $0) },
                    htmlURL: o["html_url"] as? String ?? "https://github.com/\(fullName)")
            }
            if array.count < 100 { break }
        }
        return all
    }
}