//
//  UploadPhase.swift
//  Grim
//
//  Created by rs on 13/10/2026.
//


import SwiftUI
import Security

// MARK: - Upload Progress State
private enum UploadPhase: Equatable {
    case idle
    case creatingRelease
    case fetchingRelease
    case uploading(fileName: String)
    case success(fileName: String, tagName: String, downloadURL: String)
    case failure(message: String)

    var isActive: Bool {
        switch self {
        case .creatingRelease, .fetchingRelease, .uploading: return true
        default: return false
        }
    }

    var statusText: String {
        switch self {
        case .idle:                          return "Ready to upload."
        case .creatingRelease:               return "Creating release…"
        case .fetchingRelease:               return "Checking existing release…"
        case .uploading(let name):           return "Uploading \(name)…"
        case .success(let name, let tag, _): return "✅ \(name) uploaded to \(tag)."
        case .failure(let msg):              return "❌ \(msg)"
        }
    }

    var statusColor: Color {
        switch self {
        case .success: return .green
        case .failure: return .red
        default:       return .secondary
        }
    }
}

// MARK: - Gist Phase
private enum GistPhase: Equatable {
    case idle
    case loading
    case saving
    case success(message: String)
    case failure(message: String)

    var isActive: Bool {
        self == .loading || self == .saving
    }
}

// MARK: - Clone Phase
private enum ClonePhase: Equatable {
    case idle
    case checking
    case downloading
    case extracting
    case upToDate
    case success(message: String)
    case failure(message: String)

    var isActive: Bool {
        switch self {
        case .checking, .downloading, .extracting: return true
        default: return false
        }
    }

    var buttonText: String {
        switch self {
        case .checking:    return "Checking for Updates…"
        case .downloading: return "Downloading…"
        case .extracting:  return "Extracting…"
        default:           return ""
        }
    }
}

// MARK: - Clone Record
/// Persisted so the Clone card can show what's already on disk (branch, last
/// commit, when it was pulled) and so "Pull New Updates" can skip the
/// download entirely when nothing has changed upstream.
private struct CloneRecord: Codable {
    var owner:        String
    var repo:         String
    var branch:       String
    var lastSHA:      String
    var lastPulledAt: Date
}

// MARK: - Upload History Record
private struct UploadRecord: Codable, Identifiable {
    let id:          UUID
    let fileName:    String
    let downloadURL: String
    let tagName:     String
    let date:        Date

    init(fileName: String, downloadURL: String, tagName: String) {
        self.id          = UUID()
        self.fileName    = fileName
        self.downloadURL = downloadURL
        self.tagName     = tagName
        self.date        = Date()
    }
}

// MARK: - Release Models
private struct ReleaseAsset: Identifiable {
    let id:          Int
    let name:        String
    let downloadURL: String
    let size:        Int       // bytes

    var sizeLabel: String {
        let mb = Double(size) / 1_048_576
        return mb >= 1 ? String(format: "%.1f MB", mb)
                       : String(format: "%.0f KB", Double(size) / 1024)
    }
}

private struct ReleaseInfo: Identifiable {
    let id:         Int
    let tagName:    String
    let name:       String
    let body:       String
    let prerelease: Bool
    let draft:      Bool
    let publishedAt: String   // raw ISO string — formatted on display
    let htmlURL:    String
    let assets:     [ReleaseAsset]

    var publishedLabel: String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fmt.date(from: publishedAt) {
            let rel = RelativeDateTimeFormatter()
            rel.unitsStyle = .abbreviated
            return rel.localizedString(for: date, relativeTo: Date())
        }
        return publishedAt
    }
}

private enum ReleasesPhase: Equatable {
    case idle, loading, loaded, failure(String)
}

// MARK: - Settings Model
private struct UploaderSettings: Codable {
    // Primary repo
    var owner:   String = ""
    var repo:    String = ""
    var tagName: String = "v1.0.0"
    // Secondary repo (optional)
    var secondaryOwner:   String = ""
    var secondaryRepo:    String = ""
    var secondaryTagName: String = "v1.0.0"
    // Active slot: 0 = primary, 1 = secondary
    var activeSlot: Int = 0

    var activeOwner:    String { activeSlot == 0 ? owner   : secondaryOwner }
    var activeRepoName: String { activeSlot == 0 ? repo    : secondaryRepo }
    var activeTagName:  String { activeSlot == 0 ? tagName : secondaryTagName }
    var hasSecondary:   Bool   { !secondaryOwner.isEmpty && !secondaryRepo.isEmpty }
}

// MARK: - Selected Gist (shared with AppUpdateChecker)
/// The Gist the "Update Info" editor pushes to and the in-app update checker reads from.
/// Persisted so picking a new Gist in the GitHub tool also repoints update checks.
struct UpdateGistTarget: Codable, Equatable {
    var id:       String
    var fileName: String
    var owner:    String

    static let storageKey = "github_gist_target"
    static let fallback = UpdateGistTarget(id: "d6274028b4d0b4f248c53092e432cb28",
                                           fileName: "Grim_update.Json",
                                           owner: "alsh3la")

    /// Always-latest raw URL (no commit hash in the path).
    var rawURL: String {
        let user = owner.isEmpty ? "" : "\(owner)/"
        return "https://gist.githubusercontent.com/\(user)\(id)/raw/\(fileName)"
    }

    static func load() -> UpdateGistTarget {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode(UpdateGistTarget.self, from: data),
           !saved.id.isEmpty, !saved.fileName.isEmpty {
            return saved
        }
        return fallback
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

private struct GistSummary: Identifiable, Equatable {
    let id:          String
    let description: String
    let owner:       String
    let files:       [String]
    let isPublic:    Bool
    let updatedAt:   String
}

// MARK: - Main View
struct GitHubUploaderView: View {

    var onDismiss: (() -> Void)? = nil

    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var settingsStore = AppSettingsStore.shared

    // Confirmed keychain token — only set on explicit Save tap
    @State private var token:      String = ""
    // Draft bound to the SecureField — prevents premature token flip
    @State private var tokenDraft: String = ""

    @State private var settings: UploaderSettings = UploaderSettings()

    // Upload state
    @State private var phase:              UploadPhase = .idle
    @State private var isShowingFilePicker = false
    @State private var isEditingSettings   = false
    @State private var copiedLink          = false

    // Upload history (persisted to UserDefaults)
    @State private var uploadHistory: [UploadRecord] = []
    @State private var copiedID: UUID? = nil        // which row's link was just copied

    // Releases list
    @State private var releases:      [ReleaseInfo] = []
    @State private var releasesPhase: ReleasesPhase = .idle
    @State private var expandedIDs:   Set<Int>      = []   // which releases are expanded
    @State private var copiedAssetURL: String?       = nil  // which asset link was just copied

    // Clone / Pull state — keyed by "owner/repo" so multiple repos can each
    // remember their own last-pulled commit independently.
    @State private var clonePhase:    ClonePhase = .idle
    @State private var cloneRecords:  [String: CloneRecord] = [:]

    // Gist editor state
    @State private var gistPhase:     GistPhase = .idle
    @State private var gistVersion:   String = ""
    @State private var gistTitle:     String = ""
    @State private var gistMessage:   String = ""
    @State private var gistURL:       String = ""
    @State private var gistForce:     Bool   = false
    /// Any other keys already in the Gist (notes, directURL, subtitle, notesTitle…) —
    /// preserved on push so editing the message never wipes them.
    @State private var gistExtra:     [String: Any] = [:]
    @State private var gistCopied:    Bool   = false

    // Settings sheet drafts — primary
    @State private var draftOwner: String = ""
    @State private var draftRepo:  String = ""
    @State private var draftTag:   String = ""
    // Settings sheet drafts — secondary
    @State private var draftSecondaryOwner: String = ""
    @State private var draftSecondaryRepo:  String = ""
    @State private var draftSecondaryTag:   String = "v1.0.0"

    // Selected Gist (persisted; AppUpdateChecker reads the same value)
    @State private var gistTarget = UpdateGistTarget.load()
    @State private var isPickingGist = false
    @State private var gistList: [GistSummary] = []
    @State private var gistListPhase: ReleasesPhase = .idle
    @State private var gistLookupDraft = ""
    @State private var gistLookupBusy = false
    @State private var gistLookupError: String? = nil

    private var gistID: String       { gistTarget.id }
    private var gistFileName: String { gistTarget.fileName }
    private var gistRawURL: String   { gistTarget.rawURL }

    // MARK: - Body
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                header
                repositorySection
                tokenSection
                if isConfigured { uploadSection }
                if phase != .idle { uploadStatusSection }
                if !uploadHistory.isEmpty { historySection }
                if isConfigured { releasesSection }
                if isConfigured { cloneSection }
                gistSection
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .menuScreenBackground(image: settingsStore.backgroundImage)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .tint(tokens.colors.accent)
        .toolbar {
            if let onDismiss {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark.circle.fill")
                            .symbolRenderingMode(.hierarchical)
                            .foregroundColor(tokens.colors.textSecondary)
                    }
                }
            }
        }
        .onAppear(perform: loadPersistedData)
        .fileImporter(isPresented: $isShowingFilePicker,
                      allowedContentTypes: [.item],
                      onCompletion: handleFileImport)
        .sheet(isPresented: $isEditingSettings) { settingsSheet }
        .sheet(isPresented: $isPickingGist) { gistPickerSheet }
    }

    // MARK: - Building Blocks

    private enum Kind { case primary, secondary, destructive, success }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("GITHUB · RELEASES")
                .font(tokens.typography.eyebrow)
                .tracking(tokens.typography.eyebrowTracking)
                .foregroundStyle(LinearGradient(colors: tokens.colors.eyebrowGradient,
                                                startPoint: .leading, endPoint: .trailing))
            Text("GitHub")
                .font(tokens.typography.largeTitle)
                .foregroundColor(tokens.colors.textPrimary)
        }
        .padding(.top, 4)
    }

    /// Titled grouped card — same header + group surface the Menu tab uses.
    private func section<Content: View>(
        _ title: String,
        trailing: AnyView = AnyView(EmptyView()),
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).menuSectionHeaderStyle()
                Spacer()
                trailing
            }
            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 12) {
                    content()
                }
                .padding(tokens.spacing.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var well: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tokens.colors.divider)
    }

    private func actionLabel(_ text: String, icon: String? = nil, kind: Kind = .primary,
                             busy: Bool = false, disabled: Bool = false) -> some View {
        let c = tokens.colors
        let inactive = busy || disabled
        let bg: Color
        let fg: Color
        if inactive {
            bg = c.divider; fg = c.textSecondary
        } else {
            switch kind {
            case .primary:     bg = c.accent;                                 fg = .white
            case .secondary:   bg = c.accent.opacity(0.15);                   fg = c.accent
            case .destructive: bg = c.destructive.opacity(0.15);              fg = c.destructive
            case .success:     bg = c.accents.teal.background;                fg = c.accents.teal.foreground
            }
        }
        return HStack(spacing: 8) {
            if busy { ProgressView().tint(fg) }
            else if let icon { Image(systemName: icon) }
            Text(text).font(tokens.typography.title)
        }
        .foregroundColor(fg)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(bg))
    }

    private func chipButton(_ text: String, icon: String, active: Bool = false,
                            action: @escaping () -> Void) -> some View {
        let a = tokens.colors.accents.teal
        return Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: active ? "checkmark" : icon).font(.system(size: 11, weight: .semibold))
                Text(active ? "Copied" : text).font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule().fill(active ? a.background : tokens.colors.accent.opacity(0.15)))
            .foregroundColor(active ? a.foreground : tokens.colors.accent)
        }
        .buttonStyle(PressableRowStyle())
    }

    private func badge(_ text: String, _ colors: MenuAccentColors) -> some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .bold))
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(Capsule().fill(colors.background))
            .foregroundColor(colors.foreground)
    }

    private func statusRow(icon: String, color: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundColor(color)
            Text(text).font(tokens.typography.subtitle).foregroundColor(color)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(well)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(tokens.typography.subtitle).foregroundColor(tokens.colors.textSecondary)
    }

    private func loadButton(title: String, icon: String, loading: Bool, disabled: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if loading { ProgressView().scaleEffect(0.7) } else { Image(systemName: icon) }
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(tokens.colors.accent.opacity(0.15)))
            .foregroundColor(tokens.colors.accent)
        }
        .buttonStyle(PressableRowStyle())
        .disabled(loading || disabled)
    }

    private func iconField(label: String, icon: String, text: Binding<String>,
                           placeholder: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(tokens.colors.accents.blue.foreground)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(size: 11)).foregroundColor(tokens.colors.textSecondary)
                TextField("", text: text,
                          prompt: Text(placeholder).foregroundColor(tokens.colors.textEyebrow))
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundColor(tokens.colors.textPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        }
        .padding(10)
        .background(well)
    }

    // MARK: - Repository

    private var repositorySection: some View {
        section("Repository") {
            if settings.hasSecondary {
                Picker("", selection: Binding(
                    get: { settings.activeSlot },
                    set: { newSlot in
                        guard newSlot != settings.activeSlot else { return }
                        settings.activeSlot = newSlot
                        saveSettingsQuiet()
                        releases = []; releasesPhase = .idle; expandedIDs = []; phase = .idle
                    }
                )) {
                    Text("Primary").tag(0)
                    Text("Secondary").tag(1)
                }
                .pickerStyle(.segmented)
            }

            if settings.activeOwner.isEmpty || settings.activeRepoName.isEmpty {
                Button(action: openSettingsSheet) {
                    actionLabel("Configure Repo & Tag", icon: "gearshape", kind: .secondary)
                }
                .buttonStyle(PressableRowStyle())
            } else {
                HStack(spacing: 12) {
                    iconBadge("folder.badge.gearshape", tokens.colors.accents.purple)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("\(settings.activeOwner)/\(settings.activeRepoName)")
                                .font(.system(.subheadline, design: .monospaced))
                                .foregroundColor(tokens.colors.textPrimary)
                                .lineLimit(1).truncationMode(.middle)
                            if settings.hasSecondary {
                                badge(settings.activeSlot == 0 ? "Primary" : "Secondary",
                                      tokens.colors.accents.purple)
                            }
                        }
                        caption("Tag: \(settings.activeTagName)")
                    }
                    Spacer(minLength: 0)
                    Button(action: openSettingsSheet) {
                        Image(systemName: "pencil")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(tokens.colors.accent)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(tokens.colors.accent.opacity(0.15)))
                    }
                    .buttonStyle(PressableRowStyle())
                }
            }
        }
    }

    private func iconBadge(_ icon: String, _ colors: MenuAccentColors) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: tokens.radii.iconBadge, style: .continuous)
                .fill(colors.background).frame(width: 32, height: 32)
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(colors.foreground)
        }
    }

    // MARK: - Token

    private var tokenSection: some View {
        section("GitHub Token") {
            if token.isEmpty {
                Link(destination: URL(string:
                    "https://github.com/settings/tokens/new?description=iOS-Uploader&scopes=repo,gist")!) {
                    actionLabel("Create Token on GitHub", icon: "safari", kind: .primary)
                }

                SecureField("", text: $tokenDraft,
                            prompt: Text("Paste Token Here").foregroundColor(tokens.colors.textEyebrow))
                    .foregroundColor(tokens.colors.textPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(12)
                    .background(well)

                Button(action: saveToken) {
                    actionLabel("Save Token Securely", icon: "lock.shield",
                                kind: .success, disabled: tokenDraft.isEmpty)
                }
                .buttonStyle(PressableRowStyle())
                .disabled(tokenDraft.isEmpty)
            } else {
                HStack(spacing: 12) {
                    iconBadge("checkmark.shield.fill", tokens.colors.accents.teal)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Token stored in Keychain")
                            .font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                        caption("Used for uploads, releases, clones & Gist")
                    }
                    Spacer(minLength: 0)
                    Button(action: deleteToken) {
                        Text("Remove")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(tokens.colors.destructive)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Capsule().fill(tokens.colors.destructive.opacity(0.15)))
                    }
                    .buttonStyle(PressableRowStyle())
                }
            }
        }
    }

    // MARK: - Upload

    private var uploadSection: some View {
        section("Upload File") {
            Button(action: { isShowingFilePicker = true }) {
                actionLabel(phase.isActive ? phase.statusText : "Choose File & Upload",
                            icon: "folder.badge.plus", kind: .primary, busy: phase.isActive)
            }
            .buttonStyle(PressableRowStyle())
            .disabled(phase.isActive)

            caption("Uploads to tag \"\(settings.activeTagName)\". Creates a new release or adds to an existing one.")
        }
    }

    @ViewBuilder
    private var uploadStatusSection: some View {
        switch phase {
        case .idle, .creatingRelease, .fetchingRelease, .uploading:
            EmptyView()

        case .success(let fileName, _, let downloadURL):
            section("Uploaded") {
                statusRow(icon: "checkmark.circle.fill",
                          color: tokens.colors.accents.teal.foreground,
                          text: phase.statusText.replacingOccurrences(of: "✅ ", with: ""))
                VStack(alignment: .leading, spacing: 4) {
                    Text(fileName)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(tokens.colors.textPrimary)
                    Text(downloadURL)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(tokens.colors.textSecondary)
                        .lineLimit(2).truncationMode(.middle)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(well)

                Button(action: { copyLink(downloadURL) }) {
                    actionLabel(copiedLink ? "Copied!" : "Copy Download Link",
                                icon: copiedLink ? "checkmark" : "doc.on.doc",
                                kind: copiedLink ? .success : .primary)
                }
                .buttonStyle(PressableRowStyle())

                if let url = URL(string: downloadURL) {
                    Link(destination: url) {
                        actionLabel("Open in Browser", icon: "safari", kind: .secondary)
                    }
                }
            }

        case .failure(let msg):
            statusRow(icon: "xmark.circle.fill", color: tokens.colors.destructive, text: msg)
        }
    }

    // MARK: - History

    private var historySection: some View {
        section("Upload History", trailing: AnyView(
            Button {
                withAnimation { uploadHistory.removeAll() }
                saveHistory()
            } label: {
                Text("Clear All")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(tokens.colors.destructive)
            }
        )) {
            ForEach(uploadHistory) { record in
                let wasCopied = copiedID == record.id
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.fill")
                            .font(.caption).foregroundColor(tokens.colors.accents.blue.foreground)
                        Text(record.fileName)
                            .font(.system(.subheadline, design: .monospaced))
                            .foregroundColor(tokens.colors.textPrimary)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        badge(record.tagName, tokens.colors.accents.blue)
                    }
                    (Text(record.date, style: .relative) + Text(" ago"))
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                    HStack(spacing: 8) {
                        Text(record.downloadURL)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(tokens.colors.textSecondary)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        chipButton("Copy", icon: "doc.on.doc", active: wasCopied) {
                            copyHistoryLink(record)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(well)
            }
        }
    }

    // MARK: - Releases

    private var releasesSection: some View {
        section("Releases", trailing: AnyView(
            loadButton(title: releases.isEmpty ? "Load" : "Refresh",
                       icon: releases.isEmpty ? "arrow.down.circle" : "arrow.clockwise",
                       loading: releasesPhase == .loading) {
                Task { await fetchReleases() }
            }
        )) {
            if releasesPhase == .loading {
                HStack { Spacer(); ProgressView().tint(tokens.colors.textSecondary); Spacer() }
                    .padding(.vertical, 8)
            } else if case .failure(let msg) = releasesPhase {
                statusRow(icon: "xmark.circle.fill", color: tokens.colors.destructive, text: msg)
            } else if releasesPhase == .idle {
                caption("Tap Load to fetch releases from \(settings.activeOwner)/\(settings.activeRepoName).")
            } else if releases.isEmpty {
                caption("No releases found.")
            } else {
                ForEach(releases) { release in releaseRow(release) }
            }
        }
    }

    @ViewBuilder
    private func releaseRow(_ release: ReleaseInfo) -> some View {
        let isExpanded = expandedIDs.contains(release.id)

        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.22)) {
                    if isExpanded { expandedIDs.remove(release.id) }
                    else          { expandedIDs.insert(release.id) }
                }
            } label: {
                HStack(spacing: 10) {
                    if release.draft {
                        badge("Draft", tokens.colors.accents.amber)
                    } else if release.prerelease {
                        badge("Pre", tokens.colors.accents.purple)
                    } else {
                        badge("Latest", tokens.colors.accents.teal)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(release.tagName)
                            .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                            .foregroundColor(tokens.colors.textPrimary)
                        Text("\(release.assets.count) asset\(release.assets.count == 1 ? "" : "s")  •  \(release.publishedLabel)")
                            .font(tokens.typography.subtitle)
                            .foregroundColor(tokens.colors.textSecondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(tokens.colors.chevron)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .padding(10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Rectangle().fill(tokens.colors.divider).frame(height: 0.5)
                if release.assets.isEmpty {
                    caption("No assets attached to this release.").padding(10)
                } else {
                    VStack(spacing: 6) {
                        ForEach(release.assets) { asset in assetRow(asset) }
                    }
                    .padding(10)
                }
                if let url = URL(string: release.htmlURL) {
                    Rectangle().fill(tokens.colors.divider).frame(height: 0.5)
                    Link(destination: url) {
                        HStack {
                            Image(systemName: "safari").font(.caption)
                            Text("View on GitHub").font(.system(size: 12, weight: .semibold))
                            Spacer()
                        }
                        .foregroundColor(tokens.colors.accent)
                        .padding(10)
                    }
                }
            }
        }
        .background(well)
    }

    @ViewBuilder
    private func assetRow(_ asset: ReleaseAsset) -> some View {
        let wasCopied = copiedAssetURL == asset.downloadURL
        HStack(spacing: 8) {
            Image(systemName: "doc.zipper")
                .font(.caption).foregroundColor(tokens.colors.accents.coral.foreground)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(asset.name)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                Text(asset.sizeLabel)
                    .font(.system(size: 11)).foregroundColor(tokens.colors.textSecondary)
            }
            Spacer(minLength: 4)
            chipButton("Copy", icon: "doc.on.doc", active: wasCopied) {
                UIPasteboard.general.string = asset.downloadURL
                copiedAssetURL = asset.downloadURL
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    if copiedAssetURL == asset.downloadURL { copiedAssetURL = nil }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tokens.colors.groupBackground))
    }

    // MARK: - Clone

    private var cloneSection: some View {
        section("Clone Repository", trailing: AnyView(
            Group {
                if activeCloneRecord != nil { badge("Cloned", tokens.colors.accents.teal) }
            }
        )) {
            caption("Downloads a full snapshot of \(settings.activeOwner)/\(settings.activeRepoName) into My Files → \"GitHub Clones\". Not a git clone — no history, just the current files.")

            if let record = activeCloneRecord {
                VStack(alignment: .leading, spacing: 8) {
                    cloneInfoRow("point.3.connected.trianglepath.dotted", "Branch: \(record.branch)", mono: false)
                    cloneInfoRow("number", String(record.lastSHA.prefix(7)), mono: true)
                    cloneInfoRow("clock", "Pulled \(relativeLabel(record.lastPulledAt))", mono: false)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(well)
            }

            Button(action: { Task { await cloneOrPullActiveRepo() } }) {
                actionLabel(
                    clonePhase.isActive ? clonePhase.buttonText
                        : (activeCloneRecord == nil ? "Clone Repository" : "Pull New Updates"),
                    icon: activeCloneRecord == nil ? "square.and.arrow.down" : "arrow.triangle.2.circlepath",
                    kind: .primary, busy: clonePhase.isActive)
            }
            .buttonStyle(PressableRowStyle())
            .disabled(clonePhase.isActive)

            switch clonePhase {
            case .upToDate:
                statusRow(icon: "checkmark.circle.fill", color: tokens.colors.accents.teal.foreground,
                          text: "Already up to date — no new commits on \(activeCloneRecord?.branch ?? "the default branch").")
            case .success(let msg):
                statusRow(icon: "checkmark.circle.fill", color: tokens.colors.accents.teal.foreground, text: msg)
            case .failure(let msg):
                statusRow(icon: "xmark.circle.fill", color: tokens.colors.destructive, text: msg)
            default:
                EmptyView()
            }
        }
    }

    private func cloneInfoRow(_ icon: String, _ text: String, mono: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11)).foregroundColor(tokens.colors.textSecondary).frame(width: 14)
            Text(text)
                .font(mono ? .system(.caption, design: .monospaced) : tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
        }
    }

    private func relativeLabel(_ date: Date) -> String {
        let rel = RelativeDateTimeFormatter()
        rel.unitsStyle = .abbreviated
        return rel.localizedString(for: date, relativeTo: Date())
    }

    // MARK: - Gist

    private var gistSection: some View {
        section("Update Info (Gist)", trailing: AnyView(
            loadButton(title: "Load", icon: "arrow.clockwise",
                       loading: gistPhase == .loading,
                       disabled: gistPhase.isActive || token.isEmpty) {
                Task { await loadGist() }
            }
        )) {
            if token.isEmpty {
                caption("Save your GitHub token above to use the Gist editor.")
            } else {
                gistTargetRow
                iconField(label: "Version", icon: "number", text: $gistVersion, placeholder: "e.g. 1.9.8")
                iconField(label: "Title", icon: "textformat", text: $gistTitle, placeholder: "e.g. Update Available")
                gistMessageField(text: $gistMessage, placeholder: "e.g. Bug fixes and improvements.")
                iconField(label: "IPA URL", icon: "link", text: $gistURL, placeholder: "https://github.com/…/app.ipa")

                HStack(spacing: 12) {
                    iconBadge("bolt.fill", tokens.colors.accents.amber)
                    Text("Force Update")
                        .font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                    Spacer()
                    Toggle("", isOn: $gistForce).labelsHidden().tint(tokens.colors.accent)
                }

                if !gistVersion.isEmpty {
                    Text(buildGistJSON())
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(tokens.colors.textSecondary)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(well)

                    Button(action: {
                        UIPasteboard.general.string = buildGistJSON()
                        gistCopied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { gistCopied = false }
                    }) {
                        actionLabel(gistCopied ? "Copied!" : "Copy JSON",
                                    icon: gistCopied ? "checkmark" : "doc.on.doc",
                                    kind: gistCopied ? .success : .secondary)
                    }
                    .buttonStyle(PressableRowStyle())
                }

                Button(action: { Task { await pushGist() } }) {
                    actionLabel(gistPhase == .saving ? "Pushing…" : "Push to Gist",
                                icon: "arrow.up.doc.fill", kind: .primary,
                                busy: gistPhase == .saving,
                                disabled: gistPhase.isActive || gistVersion.isEmpty)
                }
                .buttonStyle(PressableRowStyle())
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
    }

    private func gistMessageField(text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(tokens.colors.accents.blue.foreground)
                    .frame(width: 20)
                Text("Message").font(.system(size: 11)).foregroundColor(tokens.colors.textSecondary)
                Spacer()
                Text("\(text.wrappedValue.count) chars")
                    .font(.system(size: 11)).foregroundColor(tokens.colors.textSecondary)
            }

            ZStack(alignment: .topLeading) {
                GistMessageEditor(text: text).frame(height: 220)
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

    private var gistTargetRow: some View {
        HStack(spacing: 12) {
            iconBadge("doc.text.fill", tokens.colors.accents.purple)
            VStack(alignment: .leading, spacing: 2) {
                Text(gistTarget.fileName)
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                caption("Gist \(String(gistTarget.id.prefix(8)))…")
            }
            Spacer(minLength: 0)
            Button(action: openGistPicker) {
                Text("Change")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(tokens.colors.accent)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Capsule().fill(tokens.colors.accent.opacity(0.15)))
            }
            .buttonStyle(PressableRowStyle())
            .disabled(gistPhase.isActive)
        }
    }

    private var gistPickerSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                    section("Find by ID or URL") {
                        iconField(label: "Gist ID or URL", icon: "link", text: $gistLookupDraft,
                                  placeholder: "https://gist.github.com/user/…")
                        Button { Task { await lookupGist() } } label: {
                            actionLabel("Look Up Gist", icon: "magnifyingglass", kind: .secondary,
                                        busy: gistLookupBusy, disabled: gistLookupDraft.isEmpty)
                        }
                        .buttonStyle(PressableRowStyle())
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

    private func gistRow(_ g: GistSummary) -> some View {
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
                            .foregroundColor(tokens.colors.accents.blue.foreground)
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
                .buttonStyle(PressableRowStyle())
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(well)
    }

    private func openGistPicker() {
        gistLookupError = nil
        isPickingGist = true
        if gistList.isEmpty { Task { await fetchGistList() } }
    }

    private func selectGist(_ g: GistSummary, file: String) {
        gistTarget = UpdateGistTarget(id: g.id, fileName: file, owner: g.owner)
        gistTarget.save()
        // Fresh start: drop the previous Gist's fields so nothing leaks into the new file.
        gistVersion = ""; gistTitle = ""; gistMessage = ""; gistURL = ""
        gistForce = false; gistExtra = [:]
        gistPhase = .idle
        isPickingGist = false
        Task { await loadGist() }
    }

    private func gistRequest(_ url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)",             forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28",                  forHTTPHeaderField: "X-GitHub-Api-Version")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        return req
    }

    private static func parseGistSummary(_ o: [String: Any]) -> GistSummary? {
        guard let id = o["id"] as? String, let files = o["files"] as? [String: Any] else { return nil }
        return GistSummary(
            id:          id,
            description: o["description"] as? String ?? "",
            owner:       (o["owner"] as? [String: Any])?["login"] as? String ?? "",
            files:       files.keys.sorted(),
            isPublic:    o["public"] as? Bool ?? true,
            updatedAt:   o["updated_at"] as? String ?? "")
    }

    /// Accepts a bare ID, a gist.github.com page URL, a raw URL, or a `<script src="….js">` URL.
    private static func extractGistID(_ input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let q = text.firstIndex(where: { $0 == "?" || $0 == "#" }) { text = String(text[..<q]) }
        let parts = text.split(separator: "/").map(String.init)
        if let i = parts.firstIndex(of: "raw"), i > 0 { return parts[i - 1] }
        var last = parts.last ?? text
        if last.hasSuffix(".js") { last.removeLast(3) }
        return last
    }

    private func fetchGistList() async {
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

    private func lookupGist() async {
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

    // MARK: - Settings Sheet

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                Section {
                    sheetField("Owner (e.g. alsh3la)", $draftOwner)
                    sheetField("Repo (e.g. oled-editor)", $draftRepo)
                } header: { Text("Primary Repository") }
                  .listRowBackground(tokens.colors.groupBackground)

                Section {
                    sheetField("e.g. v1.0.0", $draftTag)
                } header: { Text("Primary Release Tag") }
                  footer: { Text("A new release is created if this tag doesn't exist yet.") }
                  .listRowBackground(tokens.colors.groupBackground)

                Section {
                    sheetField("Owner", $draftSecondaryOwner)
                    sheetField("Repo", $draftSecondaryRepo)
                    sheetField("Tag (e.g. v1.0.0)", $draftSecondaryTag)
                } header: { Text("Secondary Repository (Optional)") }
                  footer: { Text("Configure a second repo to quickly switch targets without re-entering settings.") }
                  .listRowBackground(tokens.colors.groupBackground)
            }
            .scrollContentBackground(.hidden)
            .background(tokens.colors.background.ignoresSafeArea())
            .navigationTitle("Repository Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { isEditingSettings = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { saveSettings() }
                        .disabled(draftOwner.isEmpty || draftRepo.isEmpty || draftTag.isEmpty)
                }
            }
        }
        .tint(tokens.colors.accent)
        .preferredColorScheme(.dark)
    }

    private func sheetField(_ placeholder: String, _ text: Binding<String>) -> some View {
        TextField("", text: text, prompt: Text(placeholder).foregroundColor(tokens.colors.textEyebrow))
            .foregroundColor(tokens.colors.textPrimary)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    // MARK: - Helpers

    private var isConfigured: Bool {
        !token.isEmpty && !settings.activeOwner.isEmpty && !settings.activeRepoName.isEmpty
    }

    private var activeRepoKey: String {
        "\(settings.activeOwner)/\(settings.activeRepoName)"
    }

    private var activeCloneRecord: CloneRecord? {
        cloneRecords[activeRepoKey]
    }

    private func loadPersistedData() {
        token = loadTokenFromKeychain()
        tokenDraft = ""
        if let data = UserDefaults.standard.data(forKey: "github_uploader_settings"),
           let saved = try? JSONDecoder().decode(UploaderSettings.self, from: data) {
            settings = saved
        }
        if let data = UserDefaults.standard.data(forKey: "github_upload_history"),
           let saved = try? JSONDecoder().decode([UploadRecord].self, from: data) {
            uploadHistory = saved
        }
        if let data = UserDefaults.standard.data(forKey: "github_clone_records"),
           let saved = try? JSONDecoder().decode([String: CloneRecord].self, from: data) {
            cloneRecords = saved
        }
    }

    private func saveToken() {
        let trimmed = tokenDraft.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        saveTokenToKeychain(trimmed)
        token = trimmed
        tokenDraft = ""
        phase = .idle
    }

    private func deleteToken() {
        deleteTokenFromKeychain()
        token = ""
        tokenDraft = ""
        phase = .idle
    }

    private func openSettingsSheet() {
        draftOwner = settings.owner
        draftRepo  = settings.repo
        draftTag   = settings.tagName
        draftSecondaryOwner = settings.secondaryOwner
        draftSecondaryRepo  = settings.secondaryRepo
        draftSecondaryTag   = settings.secondaryTagName.isEmpty ? "v1.0.0" : settings.secondaryTagName
        isEditingSettings = true
    }

    private func saveSettings() {
        settings.owner   = draftOwner.trimmingCharacters(in: .whitespaces)
        settings.repo    = draftRepo.trimmingCharacters(in: .whitespaces)
        settings.tagName = draftTag.trimmingCharacters(in: .whitespaces)
        settings.secondaryOwner   = draftSecondaryOwner.trimmingCharacters(in: .whitespaces)
        settings.secondaryRepo    = draftSecondaryRepo.trimmingCharacters(in: .whitespaces)
        settings.secondaryTagName = draftSecondaryTag.trimmingCharacters(in: .whitespaces)
        // If secondary was cleared, snap back to primary
        if !settings.hasSecondary { settings.activeSlot = 0 }
        saveSettingsQuiet()
        isEditingSettings = false
    }

    private func saveSettingsQuiet() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: "github_uploader_settings")
        }
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(uploadHistory) {
            UserDefaults.standard.set(data, forKey: "github_upload_history")
        }
    }

    private func saveCloneRecords() {
        if let data = try? JSONEncoder().encode(cloneRecords) {
            UserDefaults.standard.set(data, forKey: "github_clone_records")
        }
    }

    private func copyHistoryLink(_ record: UploadRecord) {
        UIPasteboard.general.string = record.downloadURL
        copiedID = record.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if copiedID == record.id { copiedID = nil }
        }
    }

    private func copyLink(_ url: String) {
        UIPasteboard.general.string = url
        copiedLink = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copiedLink = false }
    }

    private func buildGistJSON() -> String {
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
    private static func parseGistJSON(_ raw: String) -> [String: Any]? {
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
    private func loadGist() async {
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
    private func pushGist() async {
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

    // MARK: - Releases API

    private func fetchReleases() async {
        releasesPhase = .loading
        let owner = settings.activeOwner
        let repo  = settings.activeRepoName

        guard let url = URL(string:
            "https://api.github.com/repos/\(owner)/\(repo)/releases") else {
            releasesPhase = .failure("Invalid releases URL.")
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
                releasesPhase = .failure("No response from GitHub.")
                return
            }
            guard http.statusCode == 200 else {
                releasesPhase = .failure("GitHub returned HTTP \(http.statusCode).")
                return
            }

            guard let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                releasesPhase = .failure("Unexpected response format.")
                return
            }

            releases = array.compactMap { rel -> ReleaseInfo? in
                guard
                    let id       = rel["id"]           as? Int,
                    let tagName  = rel["tag_name"]      as? String,
                    let htmlURL  = rel["html_url"]      as? String
                else { return nil }

                let rawAssets = rel["assets"] as? [[String: Any]] ?? []
                let assets: [ReleaseAsset] = rawAssets.compactMap { a in
                    guard
                        let aid  = a["id"]                    as? Int,
                        let name = a["name"]                  as? String,
                        let dlURL = a["browser_download_url"] as? String,
                        let size = a["size"]                  as? Int
                    else { return nil }
                    return ReleaseAsset(id: aid, name: name, downloadURL: dlURL, size: size)
                }

                return ReleaseInfo(
                    id:          id,
                    tagName:     tagName,
                    name:        rel["name"]         as? String ?? tagName,
                    body:        rel["body"]         as? String ?? "",
                    prerelease:  rel["prerelease"]   as? Bool   ?? false,
                    draft:       rel["draft"]        as? Bool   ?? false,
                    publishedAt: rel["published_at"] as? String ?? "",
                    htmlURL:     htmlURL,
                    assets:      assets
                )
            }

            releasesPhase = .loaded

        } catch {
            releasesPhase = .failure(error.localizedDescription)
        }
    }

    // MARK: - Clone / Pull Repository

    /// Clones (or, if already cloned, pulls updates for) the active repo:
    /// 1. Resolves the default branch and its latest commit SHA.
    /// 2. If that SHA matches what's already on disk, stops early (`.upToDate`).
    /// 3. Otherwise downloads the repo's zipball and extracts it over the
    ///    previous copy in My Files → "GitHub Clones", then records the new SHA.
    private func cloneOrPullActiveRepo() async {
        let owner = settings.activeOwner
        let repo  = settings.activeRepoName
        guard !owner.isEmpty, !repo.isEmpty, !token.isEmpty else { return }

        let key = "\(owner)/\(repo)"
        let headers: [String: String] = [
            "Authorization":        "Bearer \(token)",
            "Accept":               "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28"
        ]

        clonePhase = .checking
        do {
            let branch    = try await fetchDefaultBranch(owner: owner, repo: repo, headers: headers)
            let latestSHA = try await fetchLatestCommitSHA(owner: owner, repo: repo, branch: branch, headers: headers)

            let destination = GitHubCloneBridge.folder(owner: owner, repo: repo)
            let alreadyOnDisk = FileManager.default.fileExists(atPath: destination.path)

            if let existing = cloneRecords[key],
               existing.lastSHA == latestSHA,
               alreadyOnDisk {
                clonePhase = .upToDate
                return
            }

            clonePhase = .downloading
            let zipURL = try await downloadZipball(owner: owner, repo: repo, ref: branch, token: token)

            clonePhase = .extracting
            try await Task.detached(priority: .userInitiated) {
                try GitHubCloneBridge.installZipball(at: zipURL, into: destination)
            }.value
            try? FileManager.default.removeItem(at: zipURL)

            cloneRecords[key] = CloneRecord(
                owner: owner, repo: repo, branch: branch,
                lastSHA: latestSHA, lastPulledAt: Date())
            saveCloneRecords()
            GitHubCloneBridge.postDownloaded()

            clonePhase = .success(message: alreadyOnDisk
                ? "Pulled the latest \(branch) into My Files → GitHub Clones."
                : "Cloned \(owner)/\(repo)@\(branch) into My Files → GitHub Clones.")

        } catch let e as GitHubAPIError {
            clonePhase = .failure(message: e.localizedDescription)
        } catch {
            clonePhase = .failure(message: error.localizedDescription)
        }
    }

    private func fetchDefaultBranch(
        owner: String, repo: String, headers: [String: String]
    ) async throws -> String {
        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)") else {
            throw GitHubAPIError.invalidURL
        }
        var req = URLRequest(url: url)
        req.allHTTPHeaderFields = headers
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw GitHubAPIError.invalidResponse }
        guard http.statusCode == 200 else {
            throw GitHubAPIError.httpError(http.statusCode, "fetching repository info")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let branch = json["default_branch"] as? String else {
            throw GitHubAPIError.missingField("default_branch")
        }
        return branch
    }

    private func fetchLatestCommitSHA(
        owner: String, repo: String, branch: String, headers: [String: String]
    ) async throws -> String {
        let encodedBranch = branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? branch
        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/commits/\(encodedBranch)") else {
            throw GitHubAPIError.invalidURL
        }
        var req = URLRequest(url: url)
        req.allHTTPHeaderFields = headers
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw GitHubAPIError.invalidResponse }
        guard http.statusCode == 200 else {
            throw GitHubAPIError.httpError(http.statusCode, "fetching latest commit")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sha = json["sha"] as? String else {
            throw GitHubAPIError.missingField("sha")
        }
        return sha
    }

    /// Downloads the repo's zipball for `ref` to a temp file and returns its URL.
    /// api.github.com responds to this endpoint with a redirect to
    /// codeload.github.com; URLSession strips custom headers like
    /// Authorization on cross-host redirects by default, which would silently
    /// break this for private repos, so a small delegate re-attaches it.
    private func downloadZipball(owner: String, repo: String, ref: String, token: String) async throws -> URL {
        let encodedRef = ref.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ref
        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/zipball/\(encodedRef)") else {
            throw GitHubAPIError.invalidURL
        }
        var req = URLRequest(url: url)
        let authHeader = "Bearer \(token)"
        req.setValue(authHeader,                     forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json",  forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28",                   forHTTPHeaderField: "X-GitHub-Api-Version")

        let delegate = RedirectPreservingSessionDelegate(authHeader: authHeader)
        let session  = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (tempURL, response) = try await session.download(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw GitHubAPIError.httpError(code, "downloading repository archive")
        }

        // session.download's temp file is deleted once this function returns,
        // so move it somewhere that survives until we've extracted it.
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(owner)-\(repo)-\(UUID().uuidString).zip")
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tempURL, to: dest)
        return dest
    }

    // MARK: - File Handling

    private func handleFileImport(result: Result<URL, Error>) {
        switch result {
        case .success(let fileURL):
            guard let copied = copyFileToTempDirectory(originalURL: fileURL) else {
                phase = .failure(message: "Could not read the selected file.")
                return
            }
            copiedLink = false
            Task { await uploadFile(fileURL: copied) }
        case .failure(let error):
            phase = .failure(message: error.localizedDescription)
        }
    }

    private func copyFileToTempDirectory(originalURL: URL) -> URL? {
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent(originalURL.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        do {
            let accessing = originalURL.startAccessingSecurityScopedResource()
            defer { if accessing { originalURL.stopAccessingSecurityScopedResource() } }
            try FileManager.default.copyItem(at: originalURL, to: dest)
            return dest
        } catch {
            print("File copy error: \(error)")
            return nil
        }
    }

    // MARK: - GitHub Release API

    private func uploadFile(fileURL: URL) async {
        let owner   = settings.activeOwner
        let repo    = settings.activeRepoName
        let tagName = settings.activeTagName

        let headers: [String: String] = [
            "Authorization":        "Bearer \(token)",
            "Accept":               "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "Content-Type":         "application/json"
        ]

        do {
            phase = .fetchingRelease
            let uploadURLString: String

            if let existing = try await fetchExistingReleaseUploadURL(
                owner: owner, repo: repo, tagName: tagName, headers: headers) {
                uploadURLString = existing
            } else {
                phase = .creatingRelease
                uploadURLString = try await createRelease(
                    owner: owner, repo: repo, tagName: tagName, headers: headers)
            }

            let fileName = fileURL.lastPathComponent
            phase = .uploading(fileName: fileName)

            let encodedName = fileName
                .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? fileName
            let fullUploadURL = uploadURLString
                .replacingOccurrences(of: "{?name,label}", with: "")
                + "?name=\(encodedName)"

            guard let uploadURL = URL(string: fullUploadURL) else {
                phase = .failure(message: "Invalid upload URL.")
                return
            }

            var req = URLRequest(url: uploadURL)
            req.httpMethod = "POST"
            req.setValue("Bearer \(token)",             forHTTPHeaderField: "Authorization")
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("2022-11-28",                  forHTTPHeaderField: "X-GitHub-Api-Version")
            req.setValue("application/octet-stream",    forHTTPHeaderField: "Content-Type")

            let (uploadData, uploadResp) = try await URLSession.shared.upload(
                for: req, fromFile: fileURL)

            guard let http = uploadResp as? HTTPURLResponse else {
                phase = .failure(message: "No HTTP response from upload.")
                return
            }

            if http.statusCode == 201 {
                let json = try? JSONSerialization.jsonObject(with: uploadData) as? [String: Any]
                let downloadURL = json?["browser_download_url"] as? String
                    ?? "https://github.com/\(owner)/\(repo)/releases/tag/\(tagName)"
                phase = .success(fileName: fileName, tagName: tagName, downloadURL: downloadURL)

                // Persist to history (newest first, cap at 50)
                let record = UploadRecord(fileName: fileName, downloadURL: downloadURL, tagName: tagName)
                uploadHistory.insert(record, at: 0)
                if uploadHistory.count > 50 { uploadHistory = Array(uploadHistory.prefix(50)) }
                saveHistory()
            } else {
                phase = .failure(message: "Asset upload failed (HTTP \(http.statusCode)).")
            }

        } catch let e as GitHubAPIError {
            phase = .failure(message: e.localizedDescription)
        } catch {
            phase = .failure(message: error.localizedDescription)
        }
    }

    private func fetchExistingReleaseUploadURL(
        owner: String, repo: String, tagName: String, headers: [String: String]
    ) async throws -> String? {
        guard let url = URL(string:
            "https://api.github.com/repos/\(owner)/\(repo)/releases/tags/\(tagName)") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.allHTTPHeaderFields = headers
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { return nil }

        switch http.statusCode {
        case 200:
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            return json?["upload_url"] as? String
        case 404:
            return nil
        default:
            throw GitHubAPIError.httpError(http.statusCode, "fetching release by tag")
        }
    }

    private func createRelease(
        owner: String, repo: String, tagName: String, headers: [String: String]
    ) async throws -> String {
        guard let url = URL(string:
            "https://api.github.com/repos/\(owner)/\(repo)/releases") else {
            throw GitHubAPIError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.allHTTPHeaderFields = headers
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "tag_name": tagName,
            "name":     "Release \(tagName)",
            "body":     "Uploaded via iOS App"
        ])

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw GitHubAPIError.invalidResponse
        }
        guard http.statusCode == 201 else {
            throw GitHubAPIError.httpError(http.statusCode, "creating release")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let uploadURL = json["upload_url"] as? String else {
            throw GitHubAPIError.missingField("upload_url")
        }
        return uploadURL
    }

    // MARK: - Keychain

    private func saveTokenToKeychain(_ value: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrAccount as String: "github_uploader_token",
            kSecValueData as String:   data
        ]
        SecItemDelete(query as CFDictionary)
        SecItemAdd(query as CFDictionary, nil)
    }

    private func loadTokenFromKeychain() -> String {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrAccount as String: "github_uploader_token",
            kSecReturnData as String:  true,
            kSecMatchLimit as String:  kSecMatchLimitOne
        ]
        var result: AnyObject?
        SecItemCopyMatching(query as CFDictionary, &result)
        guard let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { return "" }
        return value
    }

    private func deleteTokenFromKeychain() {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrAccount as String: "github_uploader_token"
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Redirect-Preserving Session Delegate

/// GitHub's zipball endpoint (api.github.com) responds with an HTTP redirect
/// to codeload.github.com. Because that's a different host, URLSession's
/// default redirect handling drops sensitive headers such as Authorization
/// before following it — which silently breaks archive downloads for private
/// repositories. Re-attaching the header here fixes that.
private final class RedirectPreservingSessionDelegate: NSObject, URLSessionTaskDelegate {
    private let authHeader: String

    init(authHeader: String) {
        self.authHeader = authHeader
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                     willPerformHTTPRedirection response: HTTPURLResponse,
                     newRequest request: URLRequest) async -> URLRequest? {
        var redirected = request
        redirected.setValue(authHeader, forHTTPHeaderField: "Authorization")
        return redirected
    }
}

// MARK: - Error Type
private enum GitHubAPIError: LocalizedError {
    case invalidURL
    case invalidResponse
    case httpError(Int, String)
    case missingField(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:              return "Constructed an invalid URL."
        case .invalidResponse:         return "Unexpected response from GitHub."
        case .httpError(let c, let s): return "GitHub returned HTTP \(c) while \(s)."
        case .missingField(let f):     return "Missing '\(f)' in GitHub response."
        }
    }
}


// MARK: - Message editor with Bold button

/// UITextView-backed editor: SwiftUI's TextEditor can't expose the selection, so this adds a
/// keyboard toolbar "Bold" button that wraps the selection in **…** (tap again to unwrap).
/// The update sheet in AppUpdateChecker renders **bold** from the stored message / notes.
private struct GistMessageEditor: UIViewRepresentable {
    @Binding var text: String

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.delegate = context.coordinator
        tv.font = .preferredFont(forTextStyle: .body)
        tv.backgroundColor = .clear
        tv.textColor = .white
        tv.tintColor = UIColor(red: 0.216, green: 0.478, blue: 0.918, alpha: 1)
        tv.keyboardAppearance = .dark
        tv.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        tv.textContainer.lineFragmentPadding = 0
        tv.autocapitalizationType = .sentences
        tv.alwaysBounceVertical = true

        let bar = UIToolbar()
        bar.sizeToFit()
        let bold = UIBarButtonItem(image: UIImage(systemName: "bold"), style: .plain,
                                   target: context.coordinator, action: #selector(Coordinator.boldTapped))
        let done = UIBarButtonItem(barButtonSystemItem: .done,
                                   target: context.coordinator, action: #selector(Coordinator.doneTapped))
        bar.items = [bold, UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil), done]
        tv.inputAccessoryView = bar

        context.coordinator.textView = tv
        tv.text = text
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        context.coordinator.parent = self
        if tv.text != text { tv.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: GistMessageEditor
        weak var textView: UITextView?
        init(_ parent: GistMessageEditor) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) { parent.text = textView.text }

        @objc func doneTapped() { textView?.resignFirstResponder() }

        @objc func boldTapped() {
            guard let tv = textView else { return }
            let ns = tv.text as NSString
            let sel = tv.selectedRange
            let marker = "**"
            var newText: String
            var newSel: NSRange

            func slice(_ loc: Int, _ len: Int) -> String? {
                guard loc >= 0, loc + len <= ns.length else { return nil }
                return ns.substring(with: NSRange(location: loc, length: len))
            }

            if sel.length == 0 {
                // No selection: insert an empty pair and park the cursor inside it.
                newText = ns.replacingCharacters(in: sel, with: marker + marker)
                newSel = NSRange(location: sel.location + 2, length: 0)
            } else if slice(sel.location - 2, 2) == marker, slice(sel.location + sel.length, 2) == marker {
                // Selection already sits inside **…** → unwrap.
                let full = NSRange(location: sel.location - 2, length: sel.length + 4)
                newText = ns.replacingCharacters(in: full, with: ns.substring(with: sel))
                newSel = NSRange(location: sel.location - 2, length: sel.length)
            } else {
                let selected = ns.substring(with: sel)
                newText = ns.replacingCharacters(in: sel, with: marker + selected + marker)
                newSel = NSRange(location: sel.location + 2, length: sel.length)
            }

            tv.text = newText
            tv.selectedRange = newSel
            parent.text = newText
        }
    }
}
