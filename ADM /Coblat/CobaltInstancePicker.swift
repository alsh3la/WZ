//
//  CobaltInstanceSheet.swift
//  Grim
//
//  Created by rs on 13/10/2026.
//


//
//  CobaltInstancePicker.swift
//  Instance settings for Cobalt, in the ADM style: URL fields, "Find Best
//  Working Instance", a searchable Community/Official browser with live
//  ✓/✗ results, and the cobalt.directory Cloudflare challenge sheet.
//

import SwiftUI
import WebKit

// MARK: - Instance sheet

struct CobaltInstanceSheet: View {
    @AppStorage(CobaltDefaults.instance) private var savedInstance = ""
    @AppStorage(CobaltDefaults.frontend) private var savedFrontend = ""

    @State private var draft = ""
    /// Only matters for Turnstile instances whose widget lives on a different
    /// domain than their API (official cobalt.tools hosts). Filled in when a
    /// row is picked; editable for hand-pasted instances.
    @State private var draftFrontend = ""

    @State private var officialRows: [CobaltDirectoryRow] = []
    @State private var communityRows: [CobaltDirectoryRow] = []
    @State private var isLoading = false
    @State private var loadError: String?

    @StateObject private var probe = CobaltInstanceProbe()

    private struct ChallengeItem: Identifiable {
        let id = UUID()
        let pageURL: URL
        let apiURL: URL
    }
    @State private var challengeItem: ChallengeItem?

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    private var isValid: Bool {
        guard let url = URL(string: draft), let scheme = url.scheme,
              scheme.hasPrefix("http"), url.host != nil else { return false }
        return true
    }

    var body: some View {
        NavigationStack {
            ZStack {
                CobaltBackdrop()

                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            intro
                            urlField
                            frontendField
                            instancesSection
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                        .padding(.bottom, 20)
                    }
                    .scrollDismissesKeyboard(.interactively)

                    actionBar
                }
            }
            .navigationTitle("Instance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Done") { dismiss() }
                        .foregroundColor(Design.textPrimary)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { Task { await reload() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .foregroundColor(Design.textSecondary)
                    .disabled(isLoading)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task { await reload() }
        .sheet(item: $challengeItem) { item in
            DirectoryChallengeSheet(pageURL: item.pageURL, apiURL: item.apiURL) { text in
                // The challenge cleared, so the page rendered — but /api/tests
                // stays WAF-blocked regardless, so the list comes from the
                // page's own text instead of JSON.
                let parsed = CobaltAPI.parseDirectoryPageText(text)
                officialRows = parsed.official
                communityRows = parsed.community
                probe.reset()
                loadError = (parsed.official.isEmpty && parsed.community.isEmpty)
                    ? "Verified, but couldn't read the instance list — cobalt.directory may have changed its layout."
                    : nil
            } onGiveUp: {
                loadError = "Couldn't verify — tap refresh to try again."
            }
        }
        .onAppear {
            draft = savedInstance
            draftFrontend = savedFrontend
            // Only pop the keyboard for a fresh setup.
            if savedInstance.isEmpty { focused = true }
        }
    }

    // MARK: Sections

    private var intro: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("COBALT INSTANCE")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(Design.signatureGradient)
                .tracking(1.5)
            Text("Cobalt resolves a link into a direct file; the Download Manager then downloads it. Pick a live instance or paste one — Turnstile instances work too, you'll just solve a quick check on first use.")
                .font(.system(size: 12))
                .foregroundColor(Design.textTertiary)
        }
    }

    private var urlField: some View {
        VStack(alignment: .leading, spacing: 6) {
            fieldLabel("API URL")
            TextField("https://your-instance.example/", text: $draft)
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(Design.textPrimary)
                .tint(Design.cyan)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focused)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Design.cardFill)
                .clipShape(RoundedRectangle(cornerRadius: Design.radiusS, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Design.radiusS, style: .continuous)
                        .stroke(draft.isEmpty || isValid ? Design.cardStroke : Design.danger.opacity(0.6), lineWidth: 1)
                )

            if !draft.isEmpty && !isValid {
                Text("Needs a valid http(s) URL")
                    .font(.system(size: 11))
                    .foregroundColor(Design.danger)
            }
        }
    }

    private var frontendField: some View {
        VStack(alignment: .leading, spacing: 6) {
            fieldLabel("FRONTEND URL · OPTIONAL")
            TextField("Leave blank to use the API URL", text: $draftFrontend)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(Design.textPrimary)
                .tint(Design.cyan)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(Design.cardFill)
                .clipShape(RoundedRectangle(cornerRadius: Design.radiusS, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Design.radiusS, style: .continuous)
                        .stroke(Design.cardStroke, lineWidth: 1)
                )
            Text("Only needed when the Turnstile widget lives on a different domain than the API, e.g. official cobalt.tools instances.")
                .font(.system(size: 10))
                .foregroundColor(Design.textTertiary)
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundColor(Design.textTertiary)
            .tracking(0.8)
    }

    private var instancesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("INSTANCES")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(Design.signatureGradient)
                    .tracking(1.2)
                Spacer()
                Link(destination: URL(string: "https://cobalt.directory/")!) {
                    HStack(spacing: 4) {
                        Image(systemName: "link").font(.system(size: 9, weight: .bold))
                        Text("cobalt.directory").font(.system(size: 10, weight: .semibold, design: .monospaced))
                    }
                    .foregroundColor(Design.textTertiary)
                }
            }

            // Probes community first (the pool that works with third-party
            // apps), falling back to official if community never loaded.
            CobaltFindBestButton(rows: communityRows.isEmpty ? officialRows : communityRows,
                                 probe: probe) { row in
                focused = false
                apply(row)
            }

            if isLoading && officialRows.isEmpty && communityRows.isEmpty {
                HStack {
                    Spacer()
                    ProgressView().tint(Design.cyan)
                    Spacer()
                }
                .padding(.vertical, 18)
            } else {
                if let loadError {
                    Text(loadError)
                        .font(.system(size: 11))
                        .foregroundColor(Design.danger)
                }
                CobaltInstanceList(official: officialRows,
                                   community: communityRows,
                                   selectedAPI: draft,
                                   tested: probe.results,
                                   probingAPI: probe.probing) { row in
                    focused = false
                    apply(row)
                }
            }
        }
    }

    // MARK: Pinned actions

    private var actionBar: some View {
        HStack(spacing: 10) {
            if !savedInstance.isEmpty {
                Button {
                    savedInstance = ""
                    savedFrontend = ""
                    dismiss()
                } label: {
                    Text("Clear")
                        .font(Design.display(14, weight: .bold))
                        .foregroundColor(Design.danger)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Design.cardFill)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Design.cardStroke, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            Button(action: save) {
                Text("Save")
                    .font(Design.display(14, weight: .bold))
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Design.signatureGradient)
                    .clipShape(Capsule())
                    .shadow(color: Design.cyan.opacity(0.4), radius: 10, y: 4)
                    .opacity(isValid ? 1 : 0.4)
            }
            .buttonStyle(.plain)
            .disabled(!isValid)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
    }

    // MARK: Logic

    private func save() {
        var normalized = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalized.hasSuffix("/") { normalized += "/" }
        savedInstance = normalized

        var frontend = draftFrontend.trimmingCharacters(in: .whitespacesAndNewlines)
        if !frontend.isEmpty {
            // A bare domain parses with scheme == nil, which makes the Origin
            // header silently skip — assume https like everywhere else here.
            if URL(string: frontend)?.scheme == nil { frontend = "https://" + frontend }
            if !frontend.hasSuffix("/") { frontend += "/" }
        }
        savedFrontend = frontend
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss()
    }

    /// The one place a directory row becomes the two URLs this sheet saves —
    /// shared by row taps and Find Best.
    private func apply(_ row: CobaltDirectoryRow) {
        draft = "https://\(row.instance.api)/"
        draftFrontend = row.instance.frontend.map { "https://\($0)/" } ?? ""
    }

    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        probe.reset() // results describe the previous list
        do {
            let feed = try await CobaltAPI.loadDirectory()
            officialRows = feed.official
            communityRows = feed.community
            loadError = nil
        } catch let challenge as CobaltDirectoryChallengeRequiredError {
            loadError = nil
            if challengeItem == nil {
                challengeItem = ChallengeItem(pageURL: challenge.pageURL, apiURL: challenge.apiURL)
            }
        } catch {
            loadError = error.localizedDescription
        }
    }
}

// MARK: - Find Best button

struct CobaltFindBestButton: View {
    let rows: [CobaltDirectoryRow]
    @ObservedObject var probe: CobaltInstanceProbe
    var onFound: (CobaltDirectoryRow) -> Void

    private var disabled: Bool { rows.isEmpty }

    var body: some View {
        VStack(spacing: 8) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                if probe.isRunning { probe.cancel() } else { probe.run(rows, onFound: onFound) }
            } label: {
                HStack(spacing: 8) {
                    if probe.isRunning {
                        ProgressView().tint(.black).scaleEffect(0.8)
                    } else {
                        Image(systemName: "bolt.fill").font(.system(size: 12, weight: .bold))
                    }
                    Text(title).font(Design.display(13, weight: .bold))
                    if probe.isRunning {
                        Spacer(minLength: 4)
                        Text("Stop").font(.system(size: 12, weight: .bold, design: .rounded)).opacity(0.7)
                    }
                }
                .foregroundColor(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .padding(.horizontal, 16)
                .background(Design.signatureGradient)
                .clipShape(Capsule())
                .opacity(disabled ? 0.4 : 1)
            }
            .buttonStyle(.plain)
            .disabled(disabled)

            if probe.isRunning, let probing = probe.probing {
                Text("Testing \(probing)…")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(Design.textTertiary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let status = probe.status {
                Text(status.message)
                    .font(.system(size: 11))
                    .foregroundColor(status.isSuccess ? Design.success : Design.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: probe.probing)
        .animation(.easeInOut(duration: 0.18), value: probe.isRunning)
    }

    private var title: String {
        guard probe.isRunning else { return "Find Best Working Instance" }
        if let p = probe.progress { return "Testing \(p.index) of \(p.total)…" }
        return "Testing instances…"
    }
}

// MARK: - Instance list

struct CobaltInstanceList: View {
    let official: [CobaltDirectoryRow]
    let community: [CobaltDirectoryRow]
    var selectedAPI: String?
    var tested: [String: Bool] = [:]
    var probingAPI: String?
    var onSelect: (CobaltDirectoryRow) -> Void

    @State private var tab: Tab = .community
    @State private var query = ""
    @State private var hideTurnstile = false
    @Namespace private var tabNamespace

    enum Tab: String, CaseIterable { case community = "Community", official = "Official" }

    private var source: [CobaltDirectoryRow] { tab == .community ? community : official }

    private var rows: [CobaltDirectoryRow] {
        let filtered = source.filter { row in
            if hideTurnstile && row.instance.turnstile { return false }
            guard !query.isEmpty else { return true }
            let q = query.lowercased()
            return row.instance.api.lowercased().contains(q)
                || (row.instance.frontend ?? "").lowercased().contains(q)
        }
        // A live probe result outranks the directory's score: answered →
        // top, failed → bottom, untested keeps score order.
        return filtered.enumerated().sorted { lhs, rhs in
            let a = rank(lhs.element), b = rank(rhs.element)
            return a == b ? lhs.offset < rhs.offset : a < b
        }.map(\.element)
    }

    private func rank(_ row: CobaltDirectoryRow) -> Int {
        switch tested[row.instance.api] {
        case .some(true):  return 0
        case .none:        return 1
        case .some(false): return 2
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                ForEach(Tab.allCases, id: \.self) { tabPill($0) }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Design.textTertiary)
                TextField("Filter by domain", text: $query)
                    .font(.system(size: 13))
                    .foregroundColor(Design.textPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundColor(Design.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
                Rectangle().fill(Design.cardStroke).frame(width: 1, height: 16)
                Button { hideTurnstile.toggle() } label: {
                    Label("No check", systemImage: hideTurnstile ? "checkmark.square.fill" : "square")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(hideTurnstile ? Design.cyan : Design.textTertiary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Design.cardFill)
            .clipShape(RoundedRectangle(cornerRadius: Design.radiusS, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Design.radiusS, style: .continuous)
                    .stroke(Design.cardStroke, lineWidth: 1)
            )

            if rows.isEmpty {
                Text(source.isEmpty ? "No instances loaded yet." : "Nothing matches that filter.")
                    .font(.system(size: 12))
                    .foregroundColor(Design.textTertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(rows) { row in
                        CobaltInstanceCard(row: row,
                                           isSelected: selectedAPI?.contains(row.instance.api) == true,
                                           testedWorking: tested[row.instance.api],
                                           isProbing: probingAPI == row.instance.api) { onSelect(row) }
                    }
                }
                .animation(.easeInOut(duration: 0.22), value: tested)
            }
        }
    }

    /// Same pill language as the Download Manager's category selector.
    private func tabPill(_ item: Tab) -> some View {
        let isSelected = tab == item
        let count = item == .community ? community.count : official.count
        return HStack(spacing: 6) {
            Text(item.rawValue)
                .font(.system(.caption, design: .rounded).weight(.bold))
            Text("\(count)")
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.black.opacity(isSelected ? 0.18 : 0))
                .clipShape(Capsule())
        }
        .foregroundColor(isSelected ? .black : Design.textSecondary)
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background {
            if isSelected {
                Capsule()
                    .fill(Color.white)
                    .shadow(color: Design.cyan.opacity(0.5), radius: 10, y: 4)
                    .matchedGeometryEffect(id: "instanceTab", in: tabNamespace)
            } else {
                Capsule()
                    .fill(Design.cardFill)
                    .overlay(Capsule().stroke(Design.cardStroke, lineWidth: 1))
            }
        }
        .contentShape(Capsule())
        .onTapGesture {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { tab = item }
        }
    }
}

// MARK: - Instance card

struct CobaltInstanceCard: View {
    let row: CobaltDirectoryRow
    var isSelected = false
    var testedWorking: Bool? = nil
    /// True while CobaltAPI.testInstance is in flight for this instance.
    var isProbing = false
    let onSelect: () -> Void

    private var instance: CobaltInstance { row.instance }

    private var scoreColor: Color {
        switch row.scoreFraction ?? 0 {
        case 0.85...:      return Design.success
        case 0.6..<0.85:   return Design.cyan
        default:           return Design.danger
        }
    }

    private var statusColor: Color {
        if let testedWorking { return testedWorking ? Design.success : Design.danger }
        return instance.online ? Design.success : Design.danger
    }

    private var detailLine: String? {
        if isProbing { return "Testing now…" }
        if let testedWorking { return testedWorking ? "Tested just now — working" : "Tested just now — no response" }
        var bits: [String] = []
        if let uptime = row.uptime { bits.append("Up \(uptime)") }
        if let codebase = row.codebase { bits.append(codebase) }
        return bits.isEmpty ? nil : bits.joined(separator: " · ")
    }

    private var detailColor: Color {
        if isProbing { return Design.cyan }
        guard let testedWorking else { return Design.textTertiary }
        return testedWorking ? Design.success : Design.danger
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 10) {
                    ZStack {
                        if isProbing {
                            ProgressView().tint(Design.cyan).scaleEffect(0.6)
                        } else {
                            Circle().fill(statusColor).frame(width: 8, height: 8)
                        }
                    }
                    .frame(width: 14, height: 14)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(instance.frontend ?? instance.api)
                            .font(.system(.subheadline, design: .rounded).weight(.bold))
                            .foregroundColor(Design.textPrimary)
                            .lineLimit(1)
                        Text(instance.api)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(Design.textTertiary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    if let fraction = row.scoreFraction {
                        Text("\(Int((fraction * 100).rounded()))%")
                            .font(Design.mono(13, weight: .bold))
                            .foregroundColor(scoreColor)
                    }

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Design.signatureGradient)
                    }
                }

                if let fraction = row.scoreFraction {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.07))
                            Capsule()
                                .fill(scoreColor)
                                .frame(width: max(3, geo.size.width * fraction))
                        }
                    }
                    .frame(height: 4)
                }

                HStack(spacing: 6) {
                    chip(instance.turnstile ? "TURNSTILE" : "NO CHECK",
                         icon: instance.turnstile ? "shield.lefthalf.filled" : "bolt.fill",
                         tint: instance.turnstile ? Design.cyan : Design.success)
                    if let services = row.servicesLabel {
                        chip(services.uppercased(), icon: "square.grid.2x2", tint: Design.textSecondary)
                    }
                    if let version = instance.version {
                        chip("V\(version)", icon: nil, tint: Design.textSecondary)
                    }
                    Spacer(minLength: 0)
                }

                if let detail = detailLine {
                    Text(detail)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(detailColor)
                        .lineLimit(1)
                }
            }
            .padding(13)
            .background(Design.cardFill)
            .clipShape(RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous)
                    .stroke(isSelected ? Design.cyan.opacity(0.55) : Design.cardStroke,
                            lineWidth: isSelected ? 1.4 : 1)
            )
        }
        .buttonStyle(.plain)
        .opacity(instance.online || isProbing || testedWorking == true ? 1 : 0.45)
        // A live ✓ overrides the directory's stale `online` flag.
        .disabled(!instance.online && testedWorking != true)
    }

    private func chip(_ text: String, icon: String?, tint: Color) -> some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon).font(.system(size: 8, weight: .bold))
            }
            Text(text).font(.system(size: 9, weight: .bold, design: .monospaced))
        }
        .foregroundColor(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.14))
        .clipShape(Capsule())
    }
}

// MARK: - cobalt.directory Cloudflare challenge

/// Shown when cobalt.directory's plain request came back as its own
/// Cloudflare check. Nothing short of a real, *visible* WebKit page gets past
/// it, so this shows one, waits for it to settle, and hands back the page's
/// rendered text (`document.body.innerText`) for `parseDirectoryPageText`.
struct DirectoryChallengeSheet: View {
    let pageURL: URL
    let apiURL: URL
    var onResolved: (String) -> Void
    var onGiveUp: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var stage: Stage = .checking
    private enum Stage { case checking, timedOut }

    var body: some View {
        NavigationStack {
            ZStack {
                CobaltBackdrop()

                VStack(spacing: 16) {
                    VStack(spacing: 10) {
                        ZStack {
                            Circle().fill(Design.cardFill).frame(width: 56, height: 56)
                            Circle().stroke(Design.cardStroke, lineWidth: 1).frame(width: 56, height: 56)
                            Image(systemName: stage == .timedOut ? "exclamationmark.triangle.fill" : "checkmark.shield")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(stage == .timedOut ? AnyShapeStyle(Design.danger) : AnyShapeStyle(Design.signatureGradient))
                        }
                        Text(stage == .timedOut ? "Still checking" : "Verifying cobalt.directory")
                            .font(Design.display(16, weight: .bold))
                            .foregroundColor(Design.textPrimary)
                        Text(stage == .timedOut
                             ? "Taking longer than expected. If a check is showing below, you can complete it — or just browse the site directly."
                             : "cobalt.directory runs a quick bot check before its instance list loads. This usually clears itself in a couple of seconds.")
                            .font(.system(size: 12))
                            .foregroundColor(Design.textTertiary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }
                    .padding(.top, 12)

                    DirectoryProbeWebView(pageURL: pageURL) { text in
                        onResolved(text)
                        dismiss()
                    }
                    .frame(height: 380)
                    .background(Design.cardFill)
                    .clipShape(RoundedRectangle(cornerRadius: Design.radiusS, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Design.radiusS, style: .continuous)
                            .stroke(Design.cardStroke, lineWidth: 1)
                    )
                    .padding(.horizontal, 20)

                    if stage == .timedOut {
                        Link(destination: URL(string: "https://cobalt.directory/")!) {
                            Text("Open cobalt.directory in Safari instead")
                                .font(.system(.caption, design: .rounded).weight(.bold))
                                .foregroundColor(Design.cyan)
                        }
                    }

                    Spacer()
                }
            }
            .navigationTitle("Verify")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") {
                        onGiveUp()
                        dismiss()
                    }
                    .foregroundColor(Design.textPrimary)
                }
            }
            .task {
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                if stage == .checking { stage = .timedOut }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// Loads the real cobalt.directory page in a visible WKWebView, waits for it
/// to settle, and reports its rendered text. (Re-fetching /api/tests from
/// inside the page was tried three ways and hit the same hard WAF block, so
/// this reads the already-rendered page instead.)
private struct DirectoryProbeWebView: UIViewRepresentable {
    let pageURL: URL
    let onTextCaptured: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onTextCaptured: onTextCaptured) }

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: pageURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onTextCaptured: (String) -> Void
        private var resolved = false

        init(onTextCaptured: @escaping (String) -> Void) {
            self.onTextCaptured = onTextCaptured
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !resolved else { return }
            resolved = true
            // Give any interactive check a moment to run and clear first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self, weak webView] in
                guard let self, let webView else { return }
                webView.evaluateJavaScript("document.body.innerText") { result, _ in
                    self.onTextCaptured((result as? String) ?? "")
                }
            }
        }
    }
}
