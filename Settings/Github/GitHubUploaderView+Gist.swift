//
//  GitHubUploaderView+Gist.swift
//  Grim
//
//  GitHub tool: Update Info (Gist) card: version + Force tile / title / message / IPA URL,
//  collapsible JSON preview with Copy, Gist picker (your Gists + lookup by ID or URL), New Gist (public or secret,
//  from the editor's fields / a template / empty), and the Gist API (load, push, create).
//  Unknown keys already in the Gist are preserved on push.
//

import SwiftUI

extension GitHubUploaderView {

    // MARK: - Gist

    private var gistSubtitle: String {
        switch gistPhase {
        case .loading: return "Loading…"
        case .saving:  return "Pushing…"
        default:       return gistVersion.isEmpty ? gistTarget.fileName : "v\(gistVersion) · \(gistTarget.fileName)"
        }
    }

    var gistSection: AnyView {
        card(.gist, title: "Update Info", icon: "doc.text", tint: tokens.colors.accents.purple,
             subtitle: gistSubtitle,
             trailing: AnyView(
                loadButton(title: "Load", icon: "arrow.clockwise",
                           loading: gistPhase == .loading,
                           disabled: gistPhase.isActive || token.isEmpty) {
                    setCollapsed(.gist, false)
                    Task { await loadGist() }
                }
             )) {
            gistTargetRow

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    iconField(label: "Version", icon: "number", text: $gistVersion, placeholder: "1.9.8")
                    gistForceTile
                }
                .fixedSize(horizontal: false, vertical: true)
                iconField(label: "Title", icon: "textformat", text: $gistTitle, placeholder: "Update Available")
                gistMessageField(text: $gistMessage, placeholder: "Bug fixes and improvements.")
                iconField(label: "IPA URL", icon: "link", text: $gistURL, placeholder: "https://github.com/…/app.ipa")
            }

            if !gistVersion.isEmpty { gistJSONPreview }

            Button(action: { Task { await pushGist() } }) {
                actionLabel(gistPhase == .saving ? "Pushing…" : "Push to Gist",
                            icon: "arrow.up", kind: .primary,
                            busy: gistPhase == .saving,
                            disabled: gistPhase.isActive || gistVersion.isEmpty)
            }
            .buttonStyle(GitHubPressStyle())
            .disabled(gistPhase.isActive || gistVersion.isEmpty)

            switch gistPhase {
            case .success(let msg):
                statusRow(icon: "checkmark.circle.fill", color: tokens.colors.accents.teal.foreground, text: msg)
            case .failure(let msg):
                statusRow(icon: "xmark.circle.fill", color: tokens.colors.destructive, text: msg)
            default:
                EmptyView()
            }
        }
    }

    /// Compact Force Update switch beside the Version field.
    var gistForceTile: some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { gistForce.toggle() }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Force").font(.system(size: 11)).foregroundColor(tokens.colors.textSecondary)
                HStack(spacing: 6) {
                    Image(systemName: gistForce ? "bolt.fill" : "bolt.slash")
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundColor(gistForce ? tokens.colors.accents.amber.foreground : tokens.colors.textSecondary)
                    Text(gistForce ? "On" : "Off")
                        .font(.system(.subheadline).weight(.semibold))
                        .foregroundColor(tokens.colors.textPrimary)
                        .contentTransition(.opacity)
                }
            }
            .padding(10)
            .frame(width: 96, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .leading)
            .background(well)
            .contentShape(Rectangle())
        }
        .buttonStyle(GitHubPressStyle())
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Force Update")
        .accessibilityValue(gistForce ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }

    /// Collapsible JSON preview with Copy.
    var gistJSONPreview: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.snappy(duration: 0.25)) { showGistJSON.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "curlybraces")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(tokens.colors.textSecondary)
                        Text("JSON Preview")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(tokens.colors.textPrimary)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(tokens.colors.chevron)
                            .rotationEffect(.degrees(showGistJSON ? 180 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                chipButton("Copy", icon: "doc.on.doc", active: gistCopied) {
                    copyFeedback(buildGistJSON(), mark: { gistCopied = true }, clear: { gistCopied = false })
                }
            }
            .padding(10)

            if showGistJSON {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(buildGistJSON())
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(tokens.colors.textSecondary)
                        .textSelection(.enabled)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                }
                .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .background(well)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    func gistMessageField(text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(tokens.colors.textSecondary)
                    .frame(width: 20)
                Text("Message").font(.system(size: 11)).foregroundColor(tokens.colors.textSecondary)
                Spacer()
                Text("\(text.wrappedValue.count) chars")
                    .font(.system(size: 11)).foregroundColor(tokens.colors.textSecondary)
                    .contentTransition(.numericText())
            }

            ZStack(alignment: .topLeading) {
                GitHubGistMessageEditor(text: text).frame(height: 220)
                if text.wrappedValue.isEmpty {
                    Text(placeholder)
                        .font(.body).foregroundColor(tokens.colors.textEyebrow)
                        .padding(.top, 8).allowsHitTesting(false)
                }
            }

            caption("Tip: select text and tap Bold above the keyboard, or wrap it in **double asterisks**.")

            if text.wrappedValue.contains("**"),
               let attr = try? AttributedString(
                    markdown: text.wrappedValue,
                    options: AttributedString.MarkdownParsingOptions(
                        interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                Text("PREVIEW")
                    .font(.system(size: 10, weight: .semibold)).tracking(1)
                    .foregroundColor(tokens.colors.textEyebrow).padding(.top, 4)
                Text(attr)
                    .font(.footnote).foregroundColor(tokens.colors.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tokens.colors.groupBackground))
            }
        }
        .padding(10)
        .background(well)
    }

    // MARK: - Gist Picker

    var gistTargetRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.text")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(tokens.colors.textSecondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(gistTarget.fileName)
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                caption("Gist \(String(gistTarget.id.prefix(8)))…")
            }
            Spacer(minLength: 0)
            chipButton("New", icon: "plus") { isCreatingGist = true }
                .disabled(gistPhase.isActive)
                .accessibilityLabel("Create a new Gist")
            chipButton("Change", icon: "arrow.left.arrow.right") { openGistPicker() }
                .disabled(gistPhase.isActive)
        }
        .padding(10)
        .background(well)
        .contextMenu {
            Button { UIPasteboard.general.string = gistTarget.id } label: {
                Label("Copy Gist ID", systemImage: "doc.on.doc")
            }
            if let url = URL(string: gistRawURL) {
                Link(destination: url) { Label("Open Raw File", systemImage: "safari") }
            }
        }
    }

    // MARK: - New Gist

    /// Presented from the "New" chip; the picker pushes the same form.
    var newGistSheet: some View {
        NavigationStack {
            newGistForm
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { isCreatingGist = false }
                    }
                }
        }
        .tint(tokens.colors.accent)
        .preferredColorScheme(.dark)
    }

    var newGistForm: some View {
        GitHubNewGistView(token: token,
                          editorJSON: gistVersion.isEmpty ? nil : buildGistJSON(),
                          onCreated: didCreateGist)
    }

    /// Adds the new Gist to the picker list and, if asked, makes it the update target.
    func didCreateGist(_ gist: GitHubGistSummary, file: String, makeTarget: Bool) {
        gistList.removeAll { $0.id == gist.id }
        gistList.insert(gist, at: 0)
        gistListPhase = .loaded
        isCreatingGist = false
        if makeTarget {
            selectGist(gist, file: file)   // closes the picker and loads the new file into the editor
            gistPhase = .success(message: "Created \(gist.isPublic ? "public" : "secret") Gist with \(file).")
        } else {
            isPickingGist = false
        }
    }

    var gistPickerSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                    section("Create") {
                        NavigationLink {
                            newGistForm
                        } label: {
                            actionLabel("New Gist", icon: "plus", kind: .primary)
                        }
                        .buttonStyle(GitHubPressStyle())
                        caption("Public or secret, starting from the editor's fields or a template.")
                    }

                    section("Find by ID or URL") {
                        iconField(label: "Gist ID or URL", icon: "link", text: $gistLookupDraft,
                                  placeholder: "https://gist.github.com/user/…")
                        Button { Task { await lookupGist() } } label: {
                            actionLabel("Look Up Gist", icon: "magnifyingglass", kind: .secondary,
                                        busy: gistLookupBusy, disabled: gistLookupDraft.isEmpty)
                        }
                        .buttonStyle(GitHubPressStyle())
                        .disabled(gistLookupBusy || gistLookupDraft.isEmpty)
                        if let msg = gistLookupError {
                            statusRow(icon: "xmark.circle.fill", color: tokens.colors.destructive, text: msg)
                        }
                        caption("Pushing only works for Gists owned by your token's account.")
                    }

                    section("Your Gists", trailing: AnyView(
                        loadButton(title: "Refresh", icon: "arrow.clockwise",
                                   loading: gistListPhase == .loading) {
                            Task { await fetchGistList() }
                        }
                    )) {
                        if gistListPhase == .loading && gistList.isEmpty {
                            HStack { Spacer(); ProgressView().tint(tokens.colors.textSecondary); Spacer() }
                                .padding(.vertical, 8)
                        } else if case .failure(let msg) = gistListPhase {
                            statusRow(icon: "xmark.circle.fill", color: tokens.colors.destructive, text: msg)
                        } else if gistList.isEmpty {
                            caption("No Gists found.")
                        } else {
                            ForEach(gistList) { g in gistRow(g) }
                        }
                    }
                }
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .menuScreenBackground(image: nil)
            .navigationTitle("Select Gist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { isPickingGist = false }
                }
            }
        }
        .tint(tokens.colors.accent)
        .preferredColorScheme(.dark)
    }

    func gistRow(_ g: GitHubGistSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(g.description.isEmpty ? "Untitled Gist" : g.description)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                badge(g.isPublic ? "Public" : "Secret",
                      g.isPublic ? tokens.colors.accents.teal : tokens.colors.accents.amber)
            }
            caption("\(String(g.id.prefix(8)))…" + (g.owner.isEmpty ? "" : " · \(g.owner)"))

            ForEach(g.files, id: \.self) { file in
                let selected = g.id == gistTarget.id && file == gistTarget.fileName
                Button { selectGist(g, file: file) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.text")
                            .font(.caption)
                            .foregroundColor(tokens.colors.textSecondary)
                        Text(file)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(tokens.colors.textPrimary)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(tokens.colors.accents.teal.foreground)
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(tokens.colors.chevron)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tokens.colors.groupBackground))
                }
                .buttonStyle(GitHubPressStyle())
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(well)
    }

    func openGistPicker() {
        gistLookupError = nil
        isPickingGist = true
        if gistList.isEmpty { Task { await fetchGistList() } }
    }

    func selectGist(_ g: GitHubGistSummary, file: String) {
        gistTarget = UpdateGistTarget(id: g.id, fileName: file, owner: g.owner)
        gistTarget.save()
        // Fresh start: drop the previous Gist's fields so nothing leaks into the new file.
        gistVersion = ""; gistTitle = ""; gistMessage = ""; gistURL = ""
        gistForce = false; gistExtra = [:]
        gistPhase = .idle
        isPickingGist = false
        Task { await loadGist() }
    }

    func gistRequest(_ url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)",             forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28",                  forHTTPHeaderField: "X-GitHub-Api-Version")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        return req
    }

    static func parseGistSummary(_ o: [String: Any]) -> GitHubGistSummary? {
        guard let id = o["id"] as? String, let files = o["files"] as? [String: Any] else { return nil }
        return GitHubGistSummary(
            id:          id,
            description: o["description"] as? String ?? "",
            owner:       (o["owner"] as? [String: Any])?["login"] as? String ?? "",
            files:       files.keys.sorted(),
            isPublic:    o["public"] as? Bool ?? true,
            updatedAt:   o["updated_at"] as? String ?? "")
    }

    /// Accepts a bare ID, a gist.github.com page URL, a raw URL, or a `<script src="….js">` URL.
    static func extractGistID(_ input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let q = text.firstIndex(where: { $0 == "?" || $0 == "#" }) { text = String(text[..<q]) }
        let parts = text.split(separator: "/").map(String.init)
        if let i = parts.firstIndex(of: "raw"), i > 0 { return parts[i - 1] }
        var last = parts.last ?? text
        if last.hasSuffix(".js") { last.removeLast(3) }
        return last
    }

    func fetchGistList() async {
        gistListPhase = .loading
        guard let url = URL(string: "https://api.github.com/gists?per_page=100") else {
            gistListPhase = .failure("Invalid Gists URL.")
            return
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: gistRequest(url))
            guard let http = response as? HTTPURLResponse else {
                gistListPhase = .failure("No response from GitHub.")
                return
            }
            guard http.statusCode == 200 else {
                gistListPhase = .failure("GitHub returned HTTP \(http.statusCode).")
                return
            }
            guard let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                gistListPhase = .failure("Unexpected response format.")
                return
            }
            let fetched = array.compactMap(Self.parseGistSummary)
            // Keep Gists added by manual lookup that aren't in the account list.
            let extras = gistList.filter { g in !fetched.contains { $0.id == g.id } }
            gistList = fetched + extras
            gistListPhase = .loaded
        } catch {
            gistListPhase = .failure(error.localizedDescription)
        }
    }

    func lookupGist() async {
        gistLookupBusy = true
        gistLookupError = nil
        defer { gistLookupBusy = false }

        let id = Self.extractGistID(gistLookupDraft)
        guard !id.isEmpty, let url = URL(string: "https://api.github.com/gists/\(id)") else {
            gistLookupError = "That doesn't look like a Gist ID or URL."
            return
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: gistRequest(url))
            guard let http = response as? HTTPURLResponse else {
                gistLookupError = "No response from GitHub."
                return
            }
            guard http.statusCode == 200 else {
                gistLookupError = http.statusCode == 404 ? "Gist not found."
                                                         : "GitHub returned HTTP \(http.statusCode)."
                return
            }
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let summary = Self.parseGistSummary(obj) else {
                gistLookupError = "GitHub sent an unreadable response."
                return
            }
            gistList.removeAll { $0.id == summary.id }
            gistList.insert(summary, at: 0)
            gistListPhase = .loaded
            gistLookupDraft = ""
        } catch {
            gistLookupError = error.localizedDescription
        }
    }

    func buildGistJSON() -> String {
        // Built with JSONSerialization so quotes / line breaks in the message are escaped
        // correctly (the old string template produced invalid JSON for multi-line text).
        var dict = gistExtra
        dict["version"] = gistVersion
        dict["url"]     = gistURL
        dict["force"]   = gistForce
        // Empty title/message are omitted: the update sheet treats a present-but-empty
        // title as a real (blank) title instead of using its default.
        if gistTitle.isEmpty   { dict.removeValue(forKey: "title") }   else { dict["title"]   = gistTitle }
        if gistMessage.isEmpty { dict.removeValue(forKey: "message") } else { dict["message"] = gistMessage }

        guard let data = try? JSONSerialization.data(
                withJSONObject: dict,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let str = String(data: data, encoding: .utf8) else { return "{}" }
        return str
    }

    // MARK: - Gist API

    /// Tolerant parse: strips BOM/whitespace, accepts comments & trailing commas (JSON5),
    /// and treats an empty file as an empty object so you can start fresh.
    static func parseGistJSON(_ raw: String) -> [String: Any]? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        if text.isEmpty { return [:] }
        guard let data = text.data(using: .utf8) else { return nil }
        if let obj = try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed]) as? [String: Any] {
            return obj
        }
        return nil
    }

    /// Fetch the current Gist content and populate the fields.
    func loadGist() async {
        gistPhase = .loading

        // Always fetch the latest raw (no cache)
        let urlStr = "https://api.github.com/gists/\(gistID)"
        guard let url = URL(string: urlStr) else {
            gistPhase = .failure(message: "Invalid Gist URL.")
            return
        }

        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)",             forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28",                  forHTTPHeaderField: "X-GitHub-Api-Version")
        req.cachePolicy = .reloadIgnoringLocalCacheData

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                gistPhase = .failure(message: "No response from GitHub.")
                return
            }
            guard http.statusCode == 200 else {
                gistPhase = .failure(message: "GitHub returned HTTP \(http.statusCode).")
                return
            }

            // Parse: gist -> files -> "infinity_update.json" -> content
            guard
                let json  = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                let files = json["files"] as? [String: Any]
            else {
                gistPhase = .failure(message: "GitHub sent an unreadable response.")
                return
            }
            // Exact file name first, then any .json file in the Gist.
            guard let fileObj = (files[gistFileName]
                                 ?? files.first(where: { $0.key.lowercased().hasSuffix(".json") })?.value)
                                as? [String: Any]
            else {
                gistPhase = .failure(message: "\(gistFileName) not found in this Gist.")
                return
            }

            // Large files are truncated in the API response → fetch the full raw file.
            var content = fileObj["content"] as? String ?? ""
            if (fileObj["truncated"] as? Bool) == true || content.isEmpty,
               let raw = fileObj["raw_url"] as? String, let rawURL = URL(string: raw) {
                var rawReq = URLRequest(url: rawURL)
                rawReq.cachePolicy = .reloadIgnoringLocalCacheData
                if let (rawData, _) = try? await URLSession.shared.data(for: rawReq),
                   let text = String(data: rawData, encoding: .utf8) {
                    content = text
                }
            }

            guard let parsed = Self.parseGistJSON(content) else {
                gistPhase = .failure(message: "\(gistFileName) isn't valid JSON. Fix it on GitHub (or clear it) and reload.")
                return
            }

            gistVersion = parsed["version"] as? String ?? ""
            gistTitle   = parsed["title"]   as? String ?? ""
            gistMessage = parsed["message"] as? String ?? ""
            gistURL     = parsed["url"]     as? String ?? ""
            gistForce   = parsed["force"]   as? Bool   ?? false
            let knownKeys: Set<String> = ["version", "title", "message", "url", "force"]
            gistExtra   = parsed.filter { !knownKeys.contains($0.key) }

            gistPhase = .success(message: "Loaded successfully.")
            // Clear success after 2s so it doesn't clutter the UI
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if case .success = gistPhase { gistPhase = .idle }
            }

        } catch {
            gistPhase = .failure(message: error.localizedDescription)
        }
    }

    /// PATCH the Gist with the current field values.
    func pushGist() async {
        gistPhase = .saving

        guard let url = URL(string: "https://api.github.com/gists/\(gistID)") else {
            gistPhase = .failure(message: "Invalid Gist URL.")
            return
        }

        let newContent = buildGistJSON()
        let body: [String: Any] = [
            "files": [
                gistFileName: ["content": newContent]
            ]
        ]

        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else {
            gistPhase = .failure(message: "Failed to encode request body.")
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "PATCH"
        req.setValue("Bearer \(token)",             forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("application/json",            forHTTPHeaderField: "Content-Type")
        req.setValue("2022-11-28",                  forHTTPHeaderField: "X-GitHub-Api-Version")
        req.httpBody = bodyData

        do {
            let (respData, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                gistPhase = .failure(message: "No response from GitHub.")
                return
            }
            if http.statusCode == 200 {
                gistPhase = .success(message: "Gist updated! Version \(gistVersion) is live.")
            } else {
                // Surface GitHub's own reason (bad token, missing gist scope, rate limit…).
                let reason = ((try? JSONSerialization.jsonObject(with: respData)) as? [String: Any])?["message"] as? String
                gistPhase = .failure(message: "GitHub HTTP \(http.statusCode)" + (reason.map { ": \($0)" } ?? "."))
            }
        } catch {
            gistPhase = .failure(message: error.localizedDescription)
        }
    }
}

// MARK: - New Gist form

/// Creates a Gist (POST /gists). Starts from the Update Info editor's current fields, a starter
/// update template, or an empty object; optionally becomes the Gist the update checker reads.
struct GitHubNewGistView: View {
    let token: String
    /// The editor's JSON, or nil when the editor is empty.
    let editorJSON: String?
    let onCreated: (GitHubGistSummary, String, Bool) -> Void

    @Environment(\.menuTokens) private var tokens

    private enum Source: String, CaseIterable, Identifiable {
        case editor, template, empty
        var id: String { rawValue }
        var title: String {
            switch self {
            case .editor:   return "Editor"
            case .template: return "Template"
            case .empty:    return "Empty"
            }
        }
    }

    @State private var description = "Grim update info"
    @State private var fileName = "Grim_update.json"
    @State private var isPublic = false
    @State private var source: Source = .template
    @State private var makeTarget = true
    @State private var busy = false
    @State private var errorText: String?
    @State private var seeded = false

    private static let template: String = {
        let dict: [String: Any] = ["version": "1.0.0", "title": "Update Available",
                                   "message": "", "url": "", "force": false]
        guard let data = try? JSONSerialization.data(withJSONObject: dict,
                                                     options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }()

    private var content: String {
        switch source {
        case .editor:   return editorJSON ?? "{}"
        case .template: return Self.template
        case .empty:    return "{}"
        }
    }

    private var trimmedName: String { fileName.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var nameProblem: String? {
        if trimmedName.isEmpty { return "Enter a file name." }
        if trimmedName.contains("/") { return "File names can't contain “/”." }
        if trimmedName.lowercased().hasPrefix("gistfile") { return "“gistfile…” names are reserved by GitHub." }
        return nil
    }

    var body: some View {
        Form {
            Section {
                TextField("", text: $description,
                          prompt: Text("Description").foregroundColor(tokens.colors.textEyebrow))
                    .foregroundColor(tokens.colors.textPrimary)
                TextField("", text: $fileName,
                          prompt: Text("File name, e.g. Grim_update.json").foregroundColor(tokens.colors.textEyebrow))
                    .font(.system(.body, design: .monospaced))
                    .foregroundColor(tokens.colors.textPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: { Text("Gist") } footer: {
                if let nameProblem { Text(nameProblem).foregroundColor(tokens.colors.destructive) }
            }
            .listRowBackground(tokens.colors.groupBackground)

            Section {
                Picker("Visibility", selection: $isPublic) {
                    Label("Secret", systemImage: "lock.fill").tag(false)
                    Label("Public", systemImage: "globe").tag(true)
                }
                .pickerStyle(.segmented)
            } header: { Text("Visibility") } footer: {
                Text(isPublic
                     ? "Anyone can find a public Gist. GitHub doesn't let you make it secret later."
                     : "Secret Gists aren't listed or searchable, but anyone with the link can read them. The update checker works with either.")
            }
            .listRowBackground(tokens.colors.groupBackground)

            Section {
                Picker("Start from", selection: $source) {
                    ForEach(Source.allCases) { s in
                        Text(s.title).tag(s).disabled(s == .editor && editorJSON == nil)
                    }
                }
                .pickerStyle(.segmented)
                Text(content)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(tokens.colors.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            } header: { Text("Content") } footer: {
                if source == .editor && editorJSON == nil {
                    Text("The editor is empty; fill in a version first or start from the template.")
                }
            }
            .listRowBackground(tokens.colors.groupBackground)

            Section {
                Toggle("Use for update checks", isOn: $makeTarget).tint(tokens.colors.accent)
            } footer: {
                Text("Makes this Gist the one the Update Info editor pushes to and the in-app update checker reads.")
            }
            .listRowBackground(tokens.colors.groupBackground)

            if let errorText {
                Section {
                    Label(errorText, systemImage: "xmark.circle.fill")
                        .font(.footnote).foregroundColor(tokens.colors.destructive)
                }
                .listRowBackground(tokens.colors.groupBackground)
            }

            Section {
                Button(action: { Task { await create() } }) {
                    HStack {
                        Spacer()
                        if busy { ProgressView().padding(.trailing, 6) }
                        Text(busy ? "Creating…" : "Create \(isPublic ? "Public" : "Secret") Gist")
                            .font(.body.weight(.semibold))
                        Spacer()
                    }
                }
                .disabled(busy || nameProblem != nil || (source == .editor && editorJSON == nil))
            }
            .listRowBackground(tokens.colors.groupBackground)
        }
        .scrollContentBackground(.hidden)
        .background(tokens.colors.background.ignoresSafeArea())
        .navigationTitle("New Gist")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !seeded else { return }
            seeded = true
            if editorJSON != nil { source = .editor }
        }
    }

    private func create() async {
        busy = true
        errorText = nil
        defer { busy = false }

        guard let url = URL(string: "https://api.github.com/gists") else { return }
        let name = trimmedName
        let body: [String: Any] = [
            "description": description.trimmingCharacters(in: .whitespacesAndNewlines),
            "public": isPublic,
            "files": [name: ["content": content.isEmpty ? "{}" : content]]
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)",             forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("application/json",            forHTTPHeaderField: "Content-Type")
        req.setValue("2022-11-28",                  forHTTPHeaderField: "X-GitHub-Api-Version")
        do {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                errorText = "No response from GitHub."
                return
            }
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            guard http.statusCode == 201 else {
                let reason = json?["message"] as? String
                switch http.statusCode {
                case 401:      errorText = "GitHub rejected the token. Save a new one in GitHub Token."
                case 403, 404: errorText = "This token can't create Gists. Create a token with the “gist” scope."
                case 422:      errorText = "GitHub didn't accept the Gist" + (reason.map { ": \($0)" } ?? ".")
                default:       errorText = "GitHub HTTP \(http.statusCode)" + (reason.map { ": \($0)" } ?? ".")
                }
                return
            }
            guard let json, let summary = GitHubUploaderView.parseGistSummary(json) else {
                errorText = "The Gist was created, but GitHub's response couldn't be read. Refresh Your Gists."
                return
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onCreated(summary, summary.files.contains(name) ? name : (summary.files.first ?? name), makeTarget)
        } catch {
            errorText = error.localizedDescription
        }
    }
}
