//
//  GitHubUploaderView.swift
//  Grim
//
//  GitHub tool: main screen (Menu tab). Card layout, top to bottom:
//    Header (account switcher) → Repository (Primary / Secondary, quick actions) → Upload →
//    Releases → Clone → Auto Pull → Update Info (Gist) → Upload History → Accounts.
//  With no account yet, the Accounts card comes first.
//
//  Cards are flat surfaces with a hairline border (no shadows, gradients or bright fills). Tap a
//  card's header to collapse it; the collapsed set is remembered ("github_collapsed_cards").
//  Quick actions in the Repository card scroll to their card. Pull to refresh re-checks the
//  active account and reloads releases.
//
//  Split across files:
//  • GitHubUploaderView.swift: state, body, card building blocks, repository / accounts /
//    upload / releases / history cards, settings sheet, Releases API
//  • GitHubUploaderView+Clone.swift: Clone card and Auto Pull card
//  • GitHubUploaderView+Gist.swift: Update Info (Gist) card, Gist picker, Gist API
//  • GitHubUploaderView+Repos.swift: Repositories picker (your repos → Primary / Secondary)
//  • GitHubUploadQueue.swift: batch uploads with progress / Cancel / Retry
//  • GitHubAccounts.swift: accounts, per-account Keychain tokens, switching
//
//  Members are internal (not private) so the extensions in the other files can use them.
//

import SwiftUI
import UniformTypeIdentifiers

// MARK: - Cards

/// Every card on the GitHub screen (order = appear-animation order).
nonisolated enum GitHubCard: String, CaseIterable, Hashable {
    case repository, upload, releases, clone, automation, gist, history, accounts
}

/// Quiet press feedback: slight scale + fade, no colour change.
struct GitHubPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

// MARK: - Main View
struct GitHubUploaderView: View {

    var onDismiss: (() -> Void)? = nil

    @Environment(\.menuTokens) var tokens
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @ObservedObject var settingsStore = AppSettingsStore.shared

    // Active account's token (GitHubAccountStore.activeToken)
    @State var token:      String = ""
    // Draft bound to the Add Account SecureField
    @State var tokenDraft: String = ""

    // Accounts (GitHubAccounts.swift)
    @ObservedObject var accountStore = GitHubAccountStore.shared
    @State var addingAccount = false
    @State var accountBusy = false
    @State var accountError: String? = nil
    @State var confirmRemoveAccount: GitHubAccount? = nil

    @State var settings: GitHubUploaderSettings = GitHubUploaderSettings()

    // Repositories picker (GitHubUploaderView+Repos.swift)
    @State var isPickingRepo = false
    @State var repoList: [GitHubRepoSummary] = []
    @State var repoListPhase: GitHubReleasesPhase = .idle
    @State var repoQuery = ""
    @State var repoFilter: GitHubRepoFilter = .all
    @State var repoChoice: GitHubRepoSummary? = nil

    // Cards
    @AppStorage("github_collapsed_cards") var collapsedRaw: String = "automation,history"
    @State var appeared = false
    @State var showAllHistory = false
    @State var showGistJSON = false
    @State var confirmClearHistory = false

    // Upload state
    @State var phase:              GitHubUploadPhase = .idle
    @State var isShowingFilePicker = false
    /// Batch uploads (progress, Cancel, several files) — GitHubUploadQueue.swift.
    @ObservedObject var uploads = GitHubUploadQueue.shared
    @State var copiedUploadID: UUID? = nil
    @State var isEditingSettings   = false
    @State var copiedLink          = false

    // Upload history (persisted to UserDefaults)
    @State var uploadHistory: [GitHubUploadRecord] = []
    @State var copiedID: UUID? = nil        // which row's link was just copied

    // Releases list
    @State var releases:      [GitHubReleaseInfo] = []
    @State var releasesPhase: GitHubReleasesPhase = .idle
    @State var expandedIDs:   Set<Int>      = []   // which releases are expanded
    @State var copiedAssetURL: String?       = nil  // which asset link was just copied

    // Clone / Pull state lives in GitHubCloneService (keyed by "owner/repo") so the
    // Clone card and Auto Pull share records and never pull the same repo twice at once.
    @ObservedObject var cloneService = GitHubCloneService.shared
    /// Which repo the Clone card works on: 0 = Primary, 1 = Secondary.
    @State var cloneSlot: Int = 0

    // Gist editor state
    @State var gistPhase:     GitHubGistPhase = .idle
    @State var gistVersion:   String = ""
    @State var gistTitle:     String = ""
    @State var gistMessage:   String = ""
    @State var gistURL:       String = ""
    @State var gistForce:     Bool   = false
    /// Any other keys already in the Gist (notes, directURL, subtitle, notesTitle…) —
    /// preserved on push so editing the message never wipes them.
    @State var gistExtra:     [String: Any] = [:]
    @State var gistCopied:    Bool   = false

    // Settings sheet drafts — primary
    @State var draftOwner: String = ""
    @State var draftRepo:  String = ""
    @State var draftTag:   String = ""
    // Settings sheet drafts — secondary
    @State var draftSecondaryOwner: String = ""
    @State var draftSecondaryRepo:  String = ""
    @State var draftSecondaryTag:   String = "v1.0.0"

    // Selected Gist (persisted; AppUpdateChecker reads the same value)
    @State var gistTarget = UpdateGistTarget.load()
    @State var isPickingGist = false
    @State var isCreatingGist = false   // New Gist sheet (GitHubNewGistView)
    @State var gistList: [GitHubGistSummary] = []
    @State var gistListPhase: GitHubReleasesPhase = .idle
    @State var gistLookupDraft = ""
    @State var gistLookupBusy = false
    @State var gistLookupError: String? = nil

    var gistID: String       { gistTarget.id }
    var gistFileName: String { gistTarget.fileName }
    var gistRawURL: String   { gistTarget.rawURL }

    // MARK: - Body
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                cardStack(proxy)
                    .padding(.horizontal, tokens.spacing.horizontalPadding)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                    .animation(.snappy(duration: 0.3), value: layoutSignature)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await refreshAll() }
        }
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
        .onAppear {
            loadPersistedData()
            cloneService.start()   // no-op if already started at launch
            appeared = true
        }
        .sensoryFeedback(.selection, trigger: collapsedRaw)
        .sensoryFeedback(.selection, trigger: accountStore.activeID)
        .sensoryFeedback(.success, trigger: copiedLink) { _, new in new }
        .fileImporter(isPresented: $isShowingFilePicker,
                      allowedContentTypes: [.item],
                      allowsMultipleSelection: true,
                      onCompletion: handleFileImport)
        .sheet(isPresented: $isEditingSettings) { settingsSheet }
        .sheet(isPresented: $isPickingRepo) { repoPickerSheet }
        .sheet(isPresented: $isPickingGist) { gistPickerSheet }
        .sheet(isPresented: $isCreatingGist) { newGistSheet }
        .onChange(of: accountStore.activeID) { _, _ in applyActiveAccount() }
        .confirmationDialog("Remove \(confirmRemoveAccount?.displayName ?? "account")?",
                            isPresented: Binding(get: { confirmRemoveAccount != nil },
                                                 set: { if !$0 { confirmRemoveAccount = nil } }),
                            titleVisibility: .visible, presenting: confirmRemoveAccount) { account in
            Button("Remove Account", role: .destructive) {
                withAnimation(.snappy) { accountStore.remove(account.id) }
            }
        } message: { _ in
            Text("Its token is deleted from the Keychain and its repository settings are cleared. Files you cloned or uploaded stay where they are.")
        }
        .confirmationDialog("Clear upload history?", isPresented: $confirmClearHistory, titleVisibility: .visible) {
            Button("Clear \(uploadHistory.count) Upload\(uploadHistory.count == 1 ? "" : "s")", role: .destructive) {
                withAnimation(.snappy) { uploadHistory.removeAll() }
                saveHistory()
            }
        } message: {
            Text("Only the list is cleared. The files stay on GitHub.")
        }
    }

    /// The cards, top to bottom. Each card is an AnyView (heap-boxed): building them all as one
    /// concrete type overflowed the main-thread stack in Debug builds.
    private struct CardEntry: Identifiable {
        let id: String
        let view: AnyView
        init(_ id: String, _ view: AnyView) { self.id = id; self.view = view }
    }

    private func cardStack(_ proxy: ScrollViewProxy) -> AnyView {
        var cards: [CardEntry] = [CardEntry("header", AnyView(header(proxy)))]
        if !accountStore.hasAccounts { cards.append(CardEntry("accounts", accountsCard)) }
        if accountStore.hasAccounts  { cards.append(CardEntry("repository", repositoryCard(proxy))) }
        if isConfigured              { cards.append(CardEntry("upload", uploadCard)) }
        if isConfigured              { cards.append(CardEntry("releases", releasesCard)) }
        if canClone                  { cards.append(CardEntry("clone", cloneSection)) }
        if canClone                  { cards.append(CardEntry("automation", cloneAutomationSection)) }
        if !token.isEmpty            { cards.append(CardEntry("gist", gistSection)) }
        if !uploadHistory.isEmpty    { cards.append(CardEntry("history", historyCard)) }
        if accountStore.hasAccounts  { cards.append(CardEntry("accounts", accountsCard)) }
        return AnyView(
            VStack(alignment: .leading, spacing: 14) {
                ForEach(cards) { entry in
                    entry.view.transition(.opacity)
                }
            }
        )
    }

    /// Changes when cards appear or disappear, so the stack animates instead of jumping.
    private var layoutSignature: String {
        "\(accountStore.accounts.count)|\(isConfigured)|\(canClone)|\(token.isEmpty)|\(uploadHistory.isEmpty)"
    }

    private func refreshAll() async {
        if let id = accountStore.activeID { _ = await accountStore.verify(id) }
        if isConfigured { await fetchReleases() }
    }

    // MARK: - Building Blocks

    enum Kind { case primary, secondary, destructive, success }

    func header(_ proxy: ScrollViewProxy) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isConfigured ? activeRepoKey.uppercased() : "GITHUB")
                    .font(tokens.typography.eyebrow)
                    .tracking(tokens.typography.eyebrowTracking)
                    .foregroundColor(tokens.colors.textEyebrow)
                    .lineLimit(1).truncationMode(.middle)
                    .contentTransition(.opacity)
                Text("GitHub")
                    .font(tokens.typography.largeTitle)
                    .foregroundColor(tokens.colors.textPrimary)
            }
            Spacer(minLength: 8)
            if accountStore.hasAccounts { accountMenu(proxy) }
        }
        .padding(.top, 4)
        .padding(.bottom, 2)
    }

    /// Avatar pill: switch account, add one, or jump to the Accounts card.
    func accountMenu(_ proxy: ScrollViewProxy) -> some View {
        Menu {
            Section("Switch Account") {
                ForEach(accountStore.accounts) { a in
                    Button { accountStore.switchTo(a.id) } label: {
                        if a.id == accountStore.activeID {
                            Label(a.displayName, systemImage: "checkmark")
                        } else {
                            Text(a.displayName)
                        }
                    }
                }
            }
            Button { startAddingAccount(proxy) } label: { Label("Add Account", systemImage: "plus") }
            Button { reveal(.accounts, proxy) } label: { Label("Manage Accounts", systemImage: "person.2") }
        } label: {
            HStack(spacing: 8) {
                if let a = accountStore.active { accountAvatar(a, size: 28) }
                Text(accountStore.active?.login ?? "")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: 110, alignment: .leading)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(tokens.colors.textSecondary)
            }
            .padding(.leading, 4).padding(.trailing, 12).padding(.vertical, 4)
            .background(Capsule().fill(tokens.colors.groupBackground))
            .overlay(Capsule().strokeBorder(tokens.colors.divider, lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .accessibilityLabel("Account \(accountStore.active?.displayName ?? "")")
        .accessibilityHint("Switch or add a GitHub account")
    }

    // MARK: Card shell

    var collapsedCards: Set<GitHubCard> {
        Set(collapsedRaw.split(separator: ",").compactMap { GitHubCard(rawValue: String($0)) })
    }

    func isCollapsed(_ id: GitHubCard) -> Bool { collapsedCards.contains(id) }

    func setCollapsed(_ id: GitHubCard, _ collapsed: Bool) {
        var set = collapsedCards
        if collapsed { set.insert(id) } else { set.remove(id) }
        let raw = set.map(\.rawValue).sorted().joined(separator: ",")
        guard raw != collapsedRaw else { return }
        withAnimation(.snappy(duration: 0.3)) { collapsedRaw = raw }
    }

    /// Expands a card and scrolls to it.
    func reveal(_ id: GitHubCard, _ proxy: ScrollViewProxy) {
        setCollapsed(id, false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            withAnimation(.snappy(duration: 0.4)) { proxy.scrollTo(id, anchor: .top) }
        }
    }

    var cardShape: RoundedRectangle { RoundedRectangle(cornerRadius: 18, style: .continuous) }

    /// Flat card: icon + title + subtitle header (tap to collapse), optional trailing control.
    func card<Content: View>(
        _ id: GitHubCard,
        title: String,
        icon: String,
        tint: MenuAccentColors,
        subtitle: String? = nil,
        collapsible: Bool = true,
        trailing: AnyView = AnyView(EmptyView()),
        @ViewBuilder content: () -> Content
    ) -> AnyView {
        let collapsed = collapsible && isCollapsed(id)
        let order = Double(GitHubCard.allCases.firstIndex(of: id) ?? 0)
        let shown = appeared || reduceMotion
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button { if collapsible { setCollapsed(id, !collapsed) } } label: {
                    HStack(spacing: 12) {
                        iconBadge(icon, tint)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(title)
                                .font(tokens.typography.title)
                                .foregroundColor(tokens.colors.textPrimary)
                            if let subtitle {
                                Text(subtitle)
                                    .font(tokens.typography.subtitle)
                                    .foregroundColor(tokens.colors.textSecondary)
                                    .lineLimit(1).truncationMode(.middle)
                                    .contentTransition(.opacity)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(collapsible)
                .accessibilityAddTraits(collapsible ? .isButton : [])
                .accessibilityHint(collapsible ? (collapsed ? "Expands the card" : "Collapses the card") : "")

                trailing

                if collapsible {
                    Button { setCollapsed(id, !collapsed) } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(tokens.colors.chevron)
                            .rotationEffect(.degrees(collapsed ? -90 : 0))
                            .frame(width: 24, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHidden(true)
                }
            }
            .padding(tokens.spacing.cardPadding)

            if !collapsed {
                VStack(alignment: .leading, spacing: 12) {
                    content()
                }
                .padding(.horizontal, tokens.spacing.cardPadding)
                .padding(.bottom, tokens.spacing.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(.opacity.combined(with: .offset(y: -6)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardShape.fill(tokens.colors.groupBackground))
        .overlay(cardShape.strokeBorder(tokens.colors.divider, lineWidth: 0.5))
        .clipShape(cardShape)
        .opacity(shown ? 1 : 0)
        .offset(y: shown ? 0 : 12)
        .animation(reduceMotion ? nil : .smooth(duration: 0.45).delay(order * 0.04), value: appeared)
        .id(id))
    }

    /// Plain titled card without collapsing (used by the Gist picker sheet).
    func section<Content: View>(
        _ title: String,
        trailing: AnyView = AnyView(EmptyView()),
        @ViewBuilder content: () -> Content
    ) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).menuSectionHeaderStyle()
                Spacer()
                trailing
            }
            VStack(alignment: .leading, spacing: 12) {
                content()
            }
            .padding(tokens.spacing.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardShape.fill(tokens.colors.groupBackground))
            .overlay(cardShape.strokeBorder(tokens.colors.divider, lineWidth: 0.5))
        })
    }

    // MARK: Controls

    var well: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tokens.colors.divider.opacity(0.7))
    }

    /// Full-width button. Primary is a solid neutral (text colour) fill; the rest are quiet wells.
    func actionLabel(_ text: String, icon: String? = nil, kind: Kind = .primary,
                     busy: Bool = false, disabled: Bool = false) -> some View {
        let c = tokens.colors
        let inactive = busy || disabled
        let bg: Color
        let fg: Color
        if inactive {
            bg = c.divider.opacity(0.7); fg = c.textSecondary
        } else {
            switch kind {
            case .primary:     bg = c.textPrimary;            fg = c.background
            case .secondary:   bg = c.divider.opacity(0.7);   fg = c.textPrimary
            case .destructive: bg = c.divider.opacity(0.7);   fg = c.destructive
            case .success:     bg = c.divider.opacity(0.7);   fg = c.accents.teal.foreground
            }
        }
        return HStack(spacing: 8) {
            if busy { ProgressView().controlSize(.small).tint(fg) }
            else if let icon { Image(systemName: icon).font(.system(size: 14, weight: .semibold)) }
            Text(text).font(tokens.typography.title)
                .contentTransition(.opacity)
        }
        .foregroundColor(fg)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 13)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(bg))
        .animation(.snappy(duration: 0.2), value: inactive)
    }

    func chipButton(_ text: String, icon: String, active: Bool = false,
                    action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: active ? "checkmark" : icon)
                    .font(.system(size: 11, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                Text(active ? "Copied" : text).font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule().fill(tokens.colors.divider.opacity(0.7)))
            .foregroundColor(active ? tokens.colors.accents.teal.foreground : tokens.colors.textPrimary)
            .animation(.snappy(duration: 0.2), value: active)
        }
        .buttonStyle(GitHubPressStyle())
    }

    func badge(_ text: String, _ colors: MenuAccentColors) -> some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .bold))
            .tracking(0.4)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .foregroundColor(colors.foreground)
            .overlay(Capsule().strokeBorder(tokens.colors.divider, lineWidth: 1))
    }

    func statusRow(icon: String, color: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundColor(color)
            Text(text).font(tokens.typography.subtitle).foregroundColor(tokens.colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(well)
        .transition(.opacity.combined(with: .offset(y: -4)))
    }

    func caption(_ text: String) -> some View {
        Text(text).font(tokens.typography.subtitle).foregroundColor(tokens.colors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    func loadButton(title: String, icon: String, loading: Bool, disabled: Bool = false,
                    action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if loading { ProgressView().controlSize(.mini) } else { Image(systemName: icon) }
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule().fill(tokens.colors.divider.opacity(0.7)))
            .foregroundColor(tokens.colors.textPrimary)
        }
        .buttonStyle(GitHubPressStyle())
        .disabled(loading || disabled)
        .opacity(disabled ? 0.5 : 1)
    }

    func iconButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tokens.colors.textPrimary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(tokens.colors.divider.opacity(0.7)))
        }
        .buttonStyle(GitHubPressStyle())
        .accessibilityLabel(label)
    }

    /// Thin neutral progress bar.
    func progressBar(_ value: Double, failed: Bool = false) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(tokens.colors.divider)
                Capsule()
                    .fill(failed ? tokens.colors.destructive : tokens.colors.textPrimary)
                    .frame(width: max(0, min(1, value)) * g.size.width)
            }
        }
        .frame(height: 4)
        .animation(.smooth(duration: 0.25), value: value)
        .accessibilityValue("\(Int(value * 100)) percent")
    }

    func iconField(label: String, icon: String, text: Binding<String>,
                   placeholder: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(tokens.colors.textSecondary)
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

    /// Neutral tile with a tinted symbol (no coloured fill).
    func iconBadge(_ icon: String, _ colors: MenuAccentColors) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: tokens.radii.iconBadge, style: .continuous)
                .fill(tokens.colors.divider.opacity(0.7)).frame(width: 32, height: 32)
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(colors.foreground)
        }
        .accessibilityHidden(true)
    }

    func hairline() -> some View {
        Rectangle().fill(tokens.colors.divider).frame(height: 0.5)
    }

    func copyFeedback(_ value: String, mark: @escaping () -> Void, clear: @escaping () -> Void) {
        UIPasteboard.general.string = value
        withAnimation(.snappy(duration: 0.2)) { mark() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            withAnimation(.snappy(duration: 0.2)) { clear() }
        }
    }

    // MARK: - Repository

    func repositoryCard(_ proxy: ScrollViewProxy) -> AnyView {
        let configured = !settings.activeOwner.isEmpty && !settings.activeRepoName.isEmpty
        return card(.repository, title: "Repository", icon: "shippingbox", tint: tokens.colors.accents.purple,
                    subtitle: configured ? "\(activeRepoKey) · \(settings.activeTagName)" : "Not configured",
                    collapsible: false,
                    trailing: AnyView(
                        HStack(spacing: 8) {
                            if !token.isEmpty {
                                iconButton("list.bullet", label: "Choose from your repositories",
                                           action: openRepoPicker)
                            }
                            iconButton("slider.horizontal.3", label: "Repository settings",
                                       action: openSettingsSheet)
                        }
                    )) {
            if settings.hasSecondary {
                Picker("Repository", selection: Binding(
                    get: { settings.activeSlot },
                    set: { newSlot in
                        guard newSlot != settings.activeSlot else { return }
                        withAnimation(.snappy) {
                            settings.activeSlot = newSlot
                            releases = []; releasesPhase = .idle; expandedIDs = []; phase = .idle
                        }
                        saveSettingsQuiet()
                    }
                )) {
                    Text("Primary").tag(0)
                    Text("Secondary").tag(1)
                }
                .pickerStyle(.segmented)
            }

            if !configured {
                HStack(spacing: 8) {
                    if !token.isEmpty {
                        Button(action: openRepoPicker) {
                            actionLabel("Choose Repository", icon: "list.bullet", kind: .primary)
                        }
                        .buttonStyle(GitHubPressStyle())
                    }
                    Button(action: openSettingsSheet) {
                        actionLabel(token.isEmpty ? "Set Up Repository" : "Enter Manually",
                                    icon: "keyboard", kind: token.isEmpty ? .primary : .secondary)
                    }
                    .buttonStyle(GitHubPressStyle())
                }
                caption("Pick one of your repositories, or type the owner, name and release tag.")
            } else if isConfigured {
                quickActions(proxy)
            }
        }
    }

    func quickActions(_ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 8) {
            quickTile("Upload", icon: "arrow.up", busy: uploads.isRunning) {
                reveal(.upload, proxy)
                isShowingFilePicker = true
            }
            quickTile("Releases", icon: "tag", busy: releasesPhase == .loading) {
                reveal(.releases, proxy)
                if releases.isEmpty { Task { await fetchReleases() } }
            }
            if canClone {
                quickTile(cloneRecord == nil ? "Clone" : "Pull", icon: "arrow.down", busy: clonePhase.isActive) {
                    reveal(.clone, proxy)
                    startCloneOrPull()
                }
            }
            quickTile("Gist", icon: "doc.text", busy: gistPhase == .loading) {
                reveal(.gist, proxy)
                if gistVersion.isEmpty && !gistPhase.isActive { Task { await loadGist() } }
            }
        }
    }

    func quickTile(_ title: String, icon: String, busy: Bool = false,
                   action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    if busy { ProgressView().controlSize(.small) }
                    else { Image(systemName: icon).font(.system(size: 17, weight: .semibold)) }
                }
                .frame(height: 22)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundColor(tokens.colors.textPrimary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(well)
            .contentShape(Rectangle())
        }
        .buttonStyle(GitHubPressStyle())
        .disabled(busy)
        .accessibilityLabel(title)
    }

    // MARK: - Accounts

    func startAddingAccount(_ proxy: ScrollViewProxy) {
        accountError = nil
        withAnimation(.snappy) { addingAccount = true }
        reveal(.accounts, proxy)
    }

    var accountsCard: AnyView {
        let has = accountStore.hasAccounts
        return card(.accounts, title: accountStore.accounts.count > 1 ? "Accounts" : "Account",
                    icon: "person.crop.circle", tint: tokens.colors.accents.blue,
                    subtitle: has ? "\(accountStore.accounts.count) signed in · \(accountStore.active?.displayName ?? "")"
                                  : "Add a GitHub token to get started",
                    collapsible: has,
                    trailing: AnyView(
                        Group {
                            if has && !addingAccount {
                                loadButton(title: "Add", icon: "plus", loading: false) {
                                    accountError = nil
                                    setCollapsed(.accounts, false)
                                    withAnimation(.snappy) { addingAccount = true }
                                }
                            }
                        }
                    )) {
            VStack(spacing: 8) {
                ForEach(accountStore.accounts) { account in
                    accountRow(account)
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }
            }

            if !has || addingAccount {
                if has { hairline() }
                addAccountForm
                    .transition(.opacity.combined(with: .offset(y: -6)))
            }

            if let accountError {
                statusRow(icon: "xmark.circle.fill", color: tokens.colors.destructive, text: accountError)
            }

            if accountStore.accounts.count > 1 && !addingAccount {
                caption("Tap an account to switch. Everything on this screen uses the active account, and each account keeps its own repositories.")
            }
        }
    }

    var addAccountForm: some View {
        let has = accountStore.hasAccounts
        return VStack(alignment: .leading, spacing: 10) {
            SecureField("", text: $tokenDraft,
                        prompt: Text("Paste a personal access token").foregroundColor(tokens.colors.textEyebrow))
                .font(.system(.subheadline, design: .monospaced))
                .foregroundColor(tokens.colors.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(saveToken)
                .padding(12)
                .background(well)

            Button(action: saveToken) {
                actionLabel(accountBusy ? "Checking Token…" : (has ? "Verify & Add Account" : "Verify & Save Token"),
                            icon: "lock.shield", kind: .primary, busy: accountBusy,
                            disabled: tokenDraft.isEmpty)
            }
            .buttonStyle(GitHubPressStyle())
            .disabled(tokenDraft.isEmpty || accountBusy)

            HStack(spacing: 8) {
                Link(destination: URL(string:
                    "https://github.com/settings/tokens/new?description=Grim-iOS&scopes=repo,gist")!) {
                    actionLabel("Create Token", icon: "safari", kind: .secondary)
                }
                .buttonStyle(GitHubPressStyle())
                if has {
                    Button {
                        tokenDraft = ""; accountError = nil
                        withAnimation(.snappy) { addingAccount = false }
                    } label: {
                        actionLabel("Cancel", kind: .secondary)
                    }
                    .buttonStyle(GitHubPressStyle())
                }
            }

            caption("The token is checked with GitHub and kept in the Keychain. A token for an account you already have replaces the old one.")
        }
    }

    private func accountRow(_ account: GitHubAccount) -> some View {
        let isActive = account.id == accountStore.activeID
        return HStack(spacing: 12) {
            Button {
                guard !isActive else { return }
                withAnimation(.snappy) { accountStore.switchTo(account.id) }
            } label: {
                HStack(spacing: 12) {
                    accountAvatar(account)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(account.displayName)
                            .font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                            .lineLimit(1)
                        if let name = account.name {
                            caption(name).lineLimit(1)
                        }
                        HStack(spacing: 4) {
                            if accountStore.verifying.contains(account.id) {
                                ProgressView().controlSize(.mini)
                                caption("Checking…")
                            } else if account.isFineGrained {
                                badge("Fine-grained", tokens.colors.accents.blue)
                            } else {
                                badge(account.has("repo") ? "repo" : "no repo",
                                      account.has("repo") ? tokens.colors.accents.teal : tokens.colors.accents.amber)
                                badge(account.has("gist") ? "gist" : "no gist",
                                      account.has("gist") ? tokens.colors.accents.teal : tokens.colors.accents.amber)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 18))
                        .foregroundColor(isActive ? tokens.colors.textPrimary : tokens.colors.chevron)
                        .contentTransition(.symbolEffect(.replace))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(GitHubPressStyle())
            .accessibilityLabel("\(account.displayName)\(isActive ? ", active" : "")")
            .accessibilityHint(isActive ? "" : "Switch to this account")

            accountOptions(account)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isActive ? tokens.colors.divider.opacity(0.9) : tokens.colors.divider.opacity(0.45))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isActive ? tokens.colors.textSecondary.opacity(0.35) : .clear, lineWidth: 1)
        )
        .animation(.snappy(duration: 0.25), value: isActive)
        .contextMenu { accountMenuItems(account) }
    }

    private func accountOptions(_ account: GitHubAccount) -> some View {
        Menu {
            accountMenuItems(account)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(tokens.colors.textPrimary)
                .frame(width: 32, height: 32)
                .background(Circle().fill(tokens.colors.divider.opacity(0.7)))
        }
        .accessibilityLabel("Options for \(account.displayName)")
    }

    @ViewBuilder
    private func accountMenuItems(_ account: GitHubAccount) -> some View {
        if account.id != accountStore.activeID {
            Button { accountStore.switchTo(account.id) } label: {
                Label("Switch to This Account", systemImage: "arrow.left.arrow.right")
            }
        }
        Button {
            Task {
                let problem = await accountStore.verify(account.id)
                withAnimation(.snappy) { accountError = problem.map { "\(account.displayName): \($0)" } }
            }
        } label: { Label("Verify Token", systemImage: "checkmark.shield") }
        if !account.login.isEmpty, let profile = URL(string: "https://github.com/\(account.login)") {
            Link(destination: profile) { Label("Open Profile", systemImage: "safari") }
        }
        Divider()
        Button(role: .destructive) { confirmRemoveAccount = account } label: {
            Label("Remove Account", systemImage: "trash")
        }
    }

    @ViewBuilder
    private func accountAvatar(_ account: GitHubAccount, size: CGFloat = 32) -> some View {
        let placeholder = ZStack {
            Circle().fill(tokens.colors.divider.opacity(0.7))
            Image(systemName: "person.fill")
                .font(.system(size: size * 0.45, weight: .medium))
                .foregroundColor(tokens.colors.textSecondary)
        }
        .frame(width: size, height: size)

        if let s = account.avatarURL, let url = URL(string: s) {
            AsyncImage(url: url, transaction: Transaction(animation: .smooth(duration: 0.25))) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill().transition(.opacity)
                } else {
                    placeholder
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .accessibilityHidden(true)
        } else {
            placeholder.accessibilityHidden(true)
        }
    }

    /// Re-reads everything that depends on the active account.
    func applyActiveAccount() {
        withAnimation(.snappy) {
            token = accountStore.activeToken
            settings = GitHubUploaderSettings.load()
            cloneSlot = settings.hasSecondary ? settings.activeSlot : 0
            releases = []; releasesPhase = .idle; expandedIDs = []
            gistList = []; gistListPhase = .idle
            repoList = []; repoListPhase = .idle; repoChoice = nil
            phase = .idle
        }
    }

    // MARK: - Upload

    private var uploadSubtitle: String {
        if uploads.isRunning { return "Uploading \(uploads.doneCount) of \(uploads.items.count)" }
        if uploads.items.isEmpty { return "To tag \(settings.activeTagName)" }
        if uploads.wasCancelled { return "Cancelled" }
        if uploads.failedCount > 0 { return "\(uploads.failedCount) failed" }
        return "\(uploads.doneCount) uploaded"
    }

    var uploadCard: AnyView {
        card(.upload, title: "Upload", icon: "arrow.up.doc", tint: tokens.colors.accents.blue,
             subtitle: uploadSubtitle,
             trailing: AnyView(
                Group {
                    if !uploads.isRunning && !uploads.items.isEmpty {
                        loadButton(title: "Clear", icon: "xmark", loading: false) {
                            withAnimation(.snappy) { uploads.clear() }
                        }
                    }
                }
             )) {
            if !uploads.items.isEmpty || uploads.isRunning {
                uploadBatchContent
            } else if case .failure(let msg) = phase {
                statusRow(icon: "xmark.circle.fill", color: tokens.colors.destructive, text: msg)
            }

            if uploads.isRunning {
                Button(role: .destructive) { uploads.cancel() } label: {
                    actionLabel("Cancel Upload", icon: "xmark", kind: .destructive)
                }
                .buttonStyle(GitHubPressStyle())
            } else {
                Button(action: { isShowingFilePicker = true }) {
                    actionLabel(uploads.items.isEmpty ? "Choose Files" : "Upload More Files",
                                icon: "plus", kind: uploads.items.isEmpty ? .primary : .secondary)
                }
                .buttonStyle(GitHubPressStyle())

                if uploads.items.isEmpty {
                    caption("Pick one or more files. They upload to \"\(settings.activeTagName)\" one after another; the release is created if the tag doesn't exist yet.")
                }
            }
        }
    }

    var uploadBatchContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Overall progress
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(uploads.stage ?? "\(uploads.doneCount) of \(uploads.items.count) uploaded")
                        .font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                        .contentTransition(.numericText())
                    Spacer()
                    Text("\(Int(uploads.overallFraction * 100))%")
                        .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                        .foregroundColor(tokens.colors.textPrimary)
                        .contentTransition(.numericText())
                }
                progressBar(uploads.overallFraction, failed: uploads.failedCount > 0 && !uploads.isRunning)
                HStack {
                    caption("\(byteLabel(uploads.sentBytes)) of \(byteLabel(uploads.totalBytes))")
                    Spacer()
                    caption(uploads.target).lineLimit(1).truncationMode(.middle)
                }
            }
            .padding(12)
            .background(well)
            .accessibilityElement(children: .combine)

            if let err = uploads.batchError {
                statusRow(icon: "xmark.circle.fill", color: tokens.colors.destructive, text: err)
            }

            VStack(spacing: 6) {
                ForEach(uploads.items) { item in
                    uploadItemRow(item)
                        .transition(.opacity.combined(with: .offset(y: -4)))
                }
            }
            .animation(.snappy(duration: 0.25), value: uploads.items.map(\.id))

            if !uploads.isRunning {
                HStack(spacing: 8) {
                    if uploads.canRetry {
                        Button { uploads.retryFailed() } label: {
                            actionLabel("Retry \(uploads.failedCount + uploads.cancelledCount)",
                                        icon: "arrow.clockwise", kind: .secondary)
                        }
                        .buttonStyle(GitHubPressStyle())
                    }
                    if uploads.doneCount > 1 {
                        Button { copyAllUploadLinks() } label: {
                            actionLabel(copiedLink ? "Copied" : "Copy \(uploads.doneCount) Links",
                                        icon: copiedLink ? "checkmark" : "doc.on.doc",
                                        kind: copiedLink ? .success : .secondary)
                        }
                        .buttonStyle(GitHubPressStyle())
                    }
                }
            }
        }
    }

    private func uploadItemRow(_ item: GitHubUploadItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                uploadStateIcon(item.state)
                    .frame(width: 18)
                Text(item.name)
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if case .done(let url) = item.state {
                    chipButton("Copy", icon: "doc.on.doc", active: copiedUploadID == item.id) {
                        copyFeedback(url, mark: { copiedUploadID = item.id },
                                     clear: { if copiedUploadID == item.id { copiedUploadID = nil } })
                    }
                } else {
                    Text(byteLabel(item.size))
                        .font(.system(size: 11)).foregroundColor(tokens.colors.textSecondary)
                }
            }
            switch item.state {
            case .uploading:
                progressBar(item.fraction)
                caption("\(byteLabel(item.sent)) of \(byteLabel(item.size))")
            case .failed(let msg):
                Text(msg).font(.system(size: 11)).foregroundColor(tokens.colors.destructive)
                    .fixedSize(horizontal: false, vertical: true)
            case .cancelled:
                Text("Cancelled").font(.system(size: 11)).foregroundColor(tokens.colors.textSecondary)
            case .queued, .done:
                EmptyView()
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(well)
        .accessibilityElement(children: .combine)
        .contextMenu {
            if case .done(let url) = item.state {
                Button { UIPasteboard.general.string = url } label: { Label("Copy Link", systemImage: "doc.on.doc") }
                if let u = URL(string: url) { Link(destination: u) { Label("Open", systemImage: "safari") } }
            }
        }
    }

    @ViewBuilder
    private func uploadStateIcon(_ state: GitHubUploadItem.State) -> some View {
        switch state {
        case .queued:
            Image(systemName: "clock").foregroundColor(tokens.colors.textSecondary)
        case .uploading:
            ProgressView().controlSize(.mini)
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundColor(tokens.colors.accents.teal.foreground)
                .transition(.scale.combined(with: .opacity))
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundColor(tokens.colors.destructive)
        case .cancelled:
            Image(systemName: "minus.circle.fill").foregroundColor(tokens.colors.textSecondary)
        }
    }

    private func byteLabel(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    private func copyAllUploadLinks() {
        let links = uploads.items.compactMap { item -> String? in
            if case .done(let url) = item.state { return url }
            return nil
        }
        copyLink(links.joined(separator: "\n"))
    }

    // MARK: - History

    var historyCard: AnyView {
        let shown = showAllHistory ? uploadHistory : Array(uploadHistory.prefix(5))
        return card(.history, title: "Upload History", icon: "clock.arrow.circlepath",
                    tint: tokens.colors.accents.amber,
                    subtitle: "\(uploadHistory.count) upload\(uploadHistory.count == 1 ? "" : "s")",
                    trailing: AnyView(
                        loadButton(title: "Clear", icon: "trash", loading: false) { confirmClearHistory = true }
                    )) {
            VStack(spacing: 6) {
                ForEach(shown) { record in
                    historyRow(record)
                        .transition(.opacity.combined(with: .offset(y: -4)))
                }
            }

            if uploadHistory.count > 5 {
                Button {
                    withAnimation(.snappy) { showAllHistory.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text(showAllHistory ? "Show Less" : "Show All \(uploadHistory.count)")
                        Image(systemName: "chevron.down")
                            .rotationEffect(.degrees(showAllHistory ? 180 : 0))
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(tokens.colors.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(GitHubPressStyle())
            }
        }
    }

    private func historyRow(_ record: GitHubUploadRecord) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "doc")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(tokens.colors.textSecondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(record.fileName)
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundColor(tokens.colors.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    badge(record.tagName, tokens.colors.accents.blue)
                    (Text(record.date, style: .relative) + Text(" ago"))
                        .font(.system(size: 11))
                        .foregroundColor(tokens.colors.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            chipButton("Copy", icon: "doc.on.doc", active: copiedID == record.id) {
                copyHistoryLink(record)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(well)
        .contextMenu {
            Button { copyHistoryLink(record) } label: { Label("Copy Link", systemImage: "doc.on.doc") }
            if let u = URL(string: record.downloadURL) {
                Link(destination: u) { Label("Open", systemImage: "safari") }
            }
            Divider()
            Button(role: .destructive) {
                withAnimation(.snappy) { uploadHistory.removeAll { $0.id == record.id } }
                saveHistory()
            } label: { Label("Remove from History", systemImage: "trash") }
        }
    }

    // MARK: - Releases

    private var releasesSubtitle: String {
        switch releasesPhase {
        case .loading: return "Loading…"
        case .loaded:  return releases.isEmpty ? "No releases" : "\(releases.count) release\(releases.count == 1 ? "" : "s")"
        case .failure: return "Couldn't load"
        default:       return "Not loaded"
        }
    }

    var releasesCard: AnyView {
        let latestID = releases.first { !$0.draft && !$0.prerelease }?.id
        return card(.releases, title: "Releases", icon: "tag", tint: tokens.colors.accents.teal,
                    subtitle: releasesSubtitle,
                    trailing: AnyView(
                        loadButton(title: releases.isEmpty ? "Load" : "Refresh",
                                   icon: releases.isEmpty ? "arrow.down" : "arrow.clockwise",
                                   loading: releasesPhase == .loading) {
                            setCollapsed(.releases, false)
                            Task { await fetchReleases() }
                        }
                    )) {
            if releasesPhase == .loading && releases.isEmpty {
                VStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(tokens.colors.divider.opacity(0.5))
                            .frame(height: 52)
                    }
                }
                .transition(.opacity)
            } else if case .failure(let msg) = releasesPhase {
                statusRow(icon: "xmark.circle.fill", color: tokens.colors.destructive, text: msg)
            } else if releasesPhase == .idle {
                caption("Tap Load, or pull down, to fetch releases from \(activeRepoKey).")
            } else if releases.isEmpty {
                caption("No releases yet.")
            } else {
                VStack(spacing: 6) {
                    ForEach(releases) { release in
                        releaseRow(release, isLatest: release.id == latestID)
                    }
                }
            }
        }
    }

    @ViewBuilder
    func releaseRow(_ release: GitHubReleaseInfo, isLatest: Bool) -> some View {
        let isExpanded = expandedIDs.contains(release.id)

        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.28)) {
                    if isExpanded { expandedIDs.remove(release.id) }
                    else          { expandedIDs.insert(release.id) }
                }
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(release.tagName)
                                .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                                .foregroundColor(tokens.colors.textPrimary)
                                .lineLimit(1)
                            if release.draft {
                                badge("Draft", tokens.colors.accents.amber)
                            } else if release.prerelease {
                                badge("Pre-release", tokens.colors.accents.purple)
                            } else if isLatest {
                                badge("Latest", tokens.colors.accents.teal)
                            }
                        }
                        Text("\(release.assets.count) asset\(release.assets.count == 1 ? "" : "s") · \(release.publishedLabel)")
                            .font(.system(size: 11))
                            .foregroundColor(tokens.colors.textSecondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(tokens.colors.chevron)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .padding(12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button { UIPasteboard.general.string = release.tagName } label: {
                    Label("Copy Tag", systemImage: "tag")
                }
                if let url = URL(string: release.htmlURL) {
                    Link(destination: url) { Label("View on GitHub", systemImage: "safari") }
                }
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    hairline().padding(.bottom, 4)
                    if release.assets.isEmpty {
                        caption("No assets attached to this release.")
                    } else {
                        ForEach(release.assets) { asset in assetRow(asset) }
                    }
                    if let url = URL(string: release.htmlURL) {
                        Link(destination: url) {
                            HStack(spacing: 6) {
                                Image(systemName: "safari")
                                Text("View on GitHub")
                                Spacer()
                                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(tokens.colors.textSecondary)
                            .padding(.vertical, 6)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .background(well)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    func assetRow(_ asset: GitHubReleaseAsset) -> some View {
        let wasCopied = copiedAssetURL == asset.downloadURL
        HStack(spacing: 8) {
            Image(systemName: "doc.zipper")
                .font(.caption).foregroundColor(tokens.colors.textSecondary)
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
                copyFeedback(asset.downloadURL, mark: { copiedAssetURL = asset.downloadURL },
                             clear: { if copiedAssetURL == asset.downloadURL { copiedAssetURL = nil } })
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tokens.colors.groupBackground))
        .contextMenu {
            Button { UIPasteboard.general.string = asset.downloadURL } label: {
                Label("Copy Link", systemImage: "doc.on.doc")
            }
            if let u = URL(string: asset.downloadURL) {
                Link(destination: u) { Label("Download in Safari", systemImage: "safari") }
            }
        }
    }

    // MARK: - Settings Sheet

    var settingsSheet: some View {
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

    func sheetField(_ placeholder: String, _ text: Binding<String>) -> some View {
        TextField("", text: text, prompt: Text(placeholder).foregroundColor(tokens.colors.textEyebrow))
            .foregroundColor(tokens.colors.textPrimary)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    // MARK: - Helpers

    var isConfigured: Bool {
        !token.isEmpty && !settings.activeOwner.isEmpty && !settings.activeRepoName.isEmpty
    }

    var activeRepoKey: String {
        "\(settings.activeOwner)/\(settings.activeRepoName)"
    }

    func loadPersistedData() {
        token = accountStore.activeToken
        tokenDraft = ""
        settings = GitHubUploaderSettings.load()
        if let data = UserDefaults.standard.data(forKey: "github_upload_history"),
           let saved = try? JSONDecoder().decode([GitHubUploadRecord].self, from: data) {
            uploadHistory = saved
        }
        cloneSlot = settings.hasSecondary ? settings.activeSlot : 0
    }

    /// Verifies the pasted token with GitHub, adds the account and switches to it.
    func saveToken() {
        let draft = tokenDraft
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        accountBusy = true
        accountError = nil
        Task {
            do {
                try await accountStore.add(token: draft)
                tokenDraft = ""
                withAnimation(.easeInOut(duration: 0.2)) { addingAccount = false }
                applyActiveAccount()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                accountError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            accountBusy = false
        }
    }

    func openSettingsSheet() {
        draftOwner = settings.owner
        draftRepo  = settings.repo
        draftTag   = settings.tagName
        draftSecondaryOwner = settings.secondaryOwner
        draftSecondaryRepo  = settings.secondaryRepo
        draftSecondaryTag   = settings.secondaryTagName.isEmpty ? "v1.0.0" : settings.secondaryTagName
        isEditingSettings = true
    }

    func saveSettings() {
        settings.owner   = draftOwner.trimmingCharacters(in: .whitespaces)
        settings.repo    = draftRepo.trimmingCharacters(in: .whitespaces)
        settings.tagName = draftTag.trimmingCharacters(in: .whitespaces)
        settings.secondaryOwner   = draftSecondaryOwner.trimmingCharacters(in: .whitespaces)
        settings.secondaryRepo    = draftSecondaryRepo.trimmingCharacters(in: .whitespaces)
        settings.secondaryTagName = draftSecondaryTag.trimmingCharacters(in: .whitespaces)
        // If secondary was cleared, snap back to primary
        if !settings.hasSecondary { settings.activeSlot = 0; cloneSlot = 0 }
        if !settings.hasSecondary { cloneService.automation.includeSecondary = false }
        saveSettingsQuiet()
        isEditingSettings = false
    }

    func saveSettingsQuiet() {
        settings.save()   // per active account
    }

    func saveHistory() {
        if let data = try? JSONEncoder().encode(uploadHistory) {
            UserDefaults.standard.set(data, forKey: "github_upload_history")
        }
    }

    func copyHistoryLink(_ record: GitHubUploadRecord) {
        UIPasteboard.general.string = record.downloadURL
        copiedID = record.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if copiedID == record.id { copiedID = nil }
        }
    }

    func copyLink(_ url: String) {
        UIPasteboard.general.string = url
        copiedLink = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copiedLink = false }
    }

    // MARK: - Releases API

    func fetchReleases() async {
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

            releases = array.compactMap { rel -> GitHubReleaseInfo? in
                guard
                    let id       = rel["id"]           as? Int,
                    let tagName  = rel["tag_name"]      as? String,
                    let htmlURL  = rel["html_url"]      as? String
                else { return nil }

                let rawAssets = rel["assets"] as? [[String: Any]] ?? []
                let assets: [GitHubReleaseAsset] = rawAssets.compactMap { a in
                    guard
                        let aid  = a["id"]                    as? Int,
                        let name = a["name"]                  as? String,
                        let dlURL = a["browser_download_url"] as? String,
                        let size = a["size"]                  as? Int
                    else { return nil }
                    return GitHubReleaseAsset(id: aid, name: name, downloadURL: dlURL, size: size)
                }

                return GitHubReleaseInfo(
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

    // MARK: - File Handling

    func handleFileImport(result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else { return }
            phase = .idle
            copiedLink = false
            uploads.start(urls: urls,
                          owner: settings.activeOwner,
                          repo: settings.activeRepoName,
                          tag: settings.activeTagName,
                          token: token) { record in
                // Saved straight to UserDefaults so history is kept even if you leave this screen
                // while the batch is still uploading.
                uploadHistory = Self.appendHistory(record)
            }
        case .failure(let error):
            phase = .failure(message: error.localizedDescription)
        }
    }

    /// Newest first, capped at 50 (same rules as before).
    static func appendHistory(_ record: GitHubUploadRecord) -> [GitHubUploadRecord] {
        let key = "github_upload_history"
        var list = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([GitHubUploadRecord].self, from: $0) } ?? []
        list.insert(record, at: 0)
        if list.count > 50 { list = Array(list.prefix(50)) }
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
        return list
    }

}
