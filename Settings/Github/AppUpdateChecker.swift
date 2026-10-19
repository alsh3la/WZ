//
//  AppUpdateChecker.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//


//
//  AppUpdateChecker.swift
//  Grim
//
//  Fetches a remote JSON config (the Gist edited from Menu → RS GitHub) and
//  presents an "update available" sheet when a newer version exists.
//  Rebuilt in SwiftUI on the Menu design tokens + Accent Theme. iOS 18.5+.
//
//  Remote JSON — only `version` is required:
//
//   {
//     "version":    "1.3.4",
//     "url":        "https://github.com/…/Grim.ipa",           // "Open download page"
//     "directURL":  "itms-services://?action=download-manifest&url=https://…/manifest.plist",
//     "title":      "Grim 1.3.4 is available",                  // optional
//     "subtitle":   "You have 1.3.2. Your data stays after updating.", // optional
//     "notesTitle": "Grim 1.3.4 — What's New",                  // optional
//     "notes": [ { "title": "Mini Player", "body": "Minimize the video player…" } ],
//     "message":    "Plain-text fallback if `notes` is empty",  // optional, supports **bold**
//     "force":      false                                       // true = no Later / Skip
//   }
//
//  Usage:
//    AppUpdateChecker.shared.check()                 // launch / become-active
//    AppUpdateChecker.shared.check(force: true)      // manual check from Settings
//

import SwiftUI
import UIKit

// MARK: - AppUpdateChecker

@MainActor
final class AppUpdateChecker {

    static let shared = AppUpdateChecker()
    private init() {}

    // Whichever Gist is currently selected in Menu → RS GitHub → Update Info.
    private var updateURL: URL {
        let raw = UpdateGistTarget.load().rawURL
        return URL(string: "\(raw)?t=\(Int(Date().timeIntervalSince1970))")
            ?? URL(string: UpdateGistTarget.fallback.rawURL)!
    }

    private let skippedVersionKey = "AppUpdateSkippedVersion"
    private var hasCheckedThisSession = false

    // MARK: Public API

    /// - Parameters:
    ///   - presenter: View controller to present on. `nil` = auto-resolve the top VC.
    ///   - force: Manual check — ignores the per-session guard and "Skip this version".
    func check(from presenter: UIViewController? = nil, force: Bool = false) {
        guard !hasCheckedThisSession || force else { return }
        hasCheckedThisSession = true

        Task { [weak self] in
            guard let self else { return }
            do {
                var request = URLRequest(url: self.updateURL,
                                         cachePolicy: .reloadIgnoringLocalCacheData,
                                         timeoutInterval: 8)
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    self.hasCheckedThisSession = false
                    return
                }
                self.handle(data: data, presenter: presenter, manual: force)
            } catch {
                self.hasCheckedThisSession = false      // allow a retry after a network failure
            }
        }
    }

    // MARK: Private

    private func handle(data: Data, presenter: UIViewController?, manual: Bool) {
        guard let payload = try? JSONDecoder().decode(UpdatePayload.self, from: data) else { return }

        let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        guard isNewer(payload.version, than: current) else { return }

        // A skipped version stays quiet for automatic checks (never for forced updates / manual checks).
        if !manual, !payload.isForced,
           UserDefaults.standard.string(forKey: skippedVersionKey) == payload.version { return }

        guard let vc = presenter ?? UIApplication.shared.topViewController() else { return }
        // Don't stack a second update sheet.
        if vc is UpdateHostingController || vc.presentedViewController is UpdateHostingController { return }
        present(payload: payload, currentVersion: current, on: vc)
    }

    private func present(payload: UpdatePayload, currentVersion: String, on vc: UIViewController) {
        let host = UpdateHostingController(rootView: AnyView(EmptyView()))
        host.rootView = AnyView(
            UpdateSheetView(
                payload: payload,
                currentVersion: currentVersion,
                onSkip: { [weak self] in
                    guard let self else { return }
                    UserDefaults.standard.set(payload.version, forKey: self.skippedVersionKey)
                },
                dismiss: { [weak host] in host?.dismiss(animated: true) }
            )
            .menuTokens(DefaultMenuTokens())
        )
        host.overrideUserInterfaceStyle = .dark
        host.view.backgroundColor = .black
        host.isModalInPresentation = payload.isForced
        host.modalPresentationStyle = .pageSheet
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = !payload.isForced
        }
        vc.present(host, animated: true)
    }

    // MARK: Version comparison

    /// `true` if `remote` is a higher semantic version than `local`.
    private func isNewer(_ remote: String, than local: String) -> Bool {
        let r = remote.split(separator: ".").compactMap { Int($0) }
        let l = local.split(separator: ".").compactMap { Int($0) }
        for i in 0..<max(r.count, l.count) {
            let rv = i < r.count ? r[i] : 0
            let lv = i < l.count ? l[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }
}

// MARK: - Payload

private struct UpdatePayload: Decodable {
    struct Note: Decodable, Identifiable {
        let title: String
        let body:  String
        var id: String { title + body }
    }

    let version:    String
    let url:        String?         // Download page / IPA link
    let directURL:  String?         // itms-services:// etc.
    let title:      String?
    let subtitle:   String?
    let notesTitle: String?
    let notes:      [Note]?
    let message:    String?         // Fallback for the What's New card
    let force:      Bool?

    var isForced: Bool { force ?? false }
    var pageURL: String { url ?? "" }
    var hasDirect: Bool { !(directURL ?? "").isEmpty }
    var hasPage: Bool { !pageURL.isEmpty }
}

// Marker class so the "don't stack sheets" check can recognise our sheet.
private final class UpdateHostingController: UIHostingController<AnyView> {}

// MARK: - Sheet UI (Menu tokens + Accent Theme)

private struct UpdateSheetView: View {
    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var accentManager = AccentThemeManager.shared

    let payload: UpdatePayload
    let currentVersion: String
    let onSkip: () -> Void
    let dismiss: () -> Void

    @State private var copied = false

    private var accent: Color { accentManager.current.accent }

    private var appName: String {
        (Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String)
            ?? (Bundle.main.infoDictionary?["CFBundleName"] as? String)
            ?? "Grim"
    }

    private var notes: [UpdatePayload.Note] { payload.notes ?? [] }
    private var hasMessage: Bool { !(payload.message ?? "").isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                hero
                if !notes.isEmpty || hasMessage { whatsNew }
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 32)
            .padding(.bottom, 16)
        }
        .scrollIndicators(.hidden)
        .menuScreenBackground(image: nil)
        .safeAreaInset(edge: .bottom, spacing: 0) { actions }
        .tint(accent)
        .preferredColorScheme(.dark)
    }

    // MARK: Hero

    private var hero: some View {
        let ring = accentManager.current.gradient
        let ringColors = ring.isEmpty ? [accent, accent] : ring + [ring[0]]

        return VStack(spacing: 14) {
            Group {
                if let icon = Self.appIcon() {
                    Image(uiImage: icon).resizable().scaledToFill()
                } else {
                    Image(systemName: "app.fill").resizable().scaledToFit()
                        .foregroundColor(tokens.colors.textSecondary).padding(14)
                }
            }
            .frame(width: 72, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 21, style: .continuous)
                    .strokeBorder(AngularGradient(colors: ringColors, center: .center), lineWidth: 2.5)
            )

            Text("UPDATE AVAILABLE")
                .font(tokens.typography.eyebrow)
                .tracking(tokens.typography.eyebrowTracking)
                .foregroundStyle(LinearGradient(colors: ring.isEmpty ? [accent, accent] : ring,
                                                startPoint: .leading, endPoint: .trailing))

            Text(payload.title ?? "\(appName) \(payload.version) is available")
                .font(.system(size: 26, weight: .heavy, design: .rounded))
                .foregroundColor(tokens.colors.textPrimary)
                .multilineTextAlignment(.center)

            versionPill

            Text(markup(payload.subtitle ?? "Your downloads and settings stay after updating."))
                .font(tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private var versionPill: some View {
        HStack(spacing: 8) {
            Text(currentVersion)
                .foregroundColor(tokens.colors.textSecondary)
            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(tokens.colors.textSecondary)
            Text(payload.version)
                .foregroundColor(accent)
        }
        .font(.system(size: 13, weight: .bold, design: .monospaced))
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(Capsule().fill(accent.opacity(0.15)))
    }

    // MARK: What's New

    private var whatsNew: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What's New").menuSectionHeaderStyle()

            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 14) {
                    Text(payload.notesTitle ?? "\(appName) \(payload.version) — What's New")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundColor(tokens.colors.textPrimary)

                    if notes.isEmpty {
                        Text(markup(payload.message ?? ""))
                            .font(.system(size: 14))
                            .foregroundColor(tokens.colors.textPrimary.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ForEach(notes) { noteRow($0) }
                    }
                }
                .padding(tokens.spacing.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func noteRow(_ note: UpdatePayload.Note) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: tokens.radii.iconBadge, style: .continuous)
                    .fill(accent.opacity(0.15))
                    .frame(width: 28, height: 28)
                Image(systemName: "sparkle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(accent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(note.title)
                    .font(tokens.typography.title)
                    .foregroundColor(tokens.colors.textPrimary)
                if !note.body.isEmpty {
                    Text(markup(note.body))
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Actions (pinned)

    private var actions: some View {
        VStack(spacing: 10) {
            if payload.hasDirect {
                Button(action: directTapped) {
                    actionLabel("Install via Direct Link", icon: "link", filled: true)
                }
                .buttonStyle(PressableRowStyle())
                Text("Use the direct link to install the latest version.")
                    .font(.system(size: 12))
                    .foregroundColor(tokens.colors.textSecondary)
            }

            if payload.hasPage {
                Button(action: pageTapped) {
                    actionLabel("Open download page", icon: "safari", filled: !payload.hasDirect)
                }
                .buttonStyle(PressableRowStyle())
            }

            if payload.hasDirect || payload.hasPage { copyControl }

            if !payload.isForced {
                HStack {
                    textButton("Skip this version") { onSkip(); dismiss() }
                    textButton("Later") { dismiss() }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.92)],
                           startPoint: .top, endPoint: .center)
                .ignoresSafeArea()
        )
    }

    private func actionLabel(_ text: String, icon: String, filled: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
            Text(text).font(tokens.typography.title)
        }
        .foregroundColor(filled ? .white : accent)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(filled ? accent : accent.opacity(0.15))
        )
    }

    private func textButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(tokens.colors.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(PressableRowStyle())
    }

    /// With a direct link: a small menu (direct / page). Otherwise copies the page URL.
    @ViewBuilder
    private var copyControl: some View {
        let label = HStack(spacing: 6) {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
            Text(copied ? "Copied!" : "Copy Link")
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundColor(copied ? tokens.colors.accents.teal.foreground : tokens.colors.textSecondary)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Capsule().fill(copied ? tokens.colors.accents.teal.background : tokens.colors.groupBackground))

        if payload.hasDirect && payload.hasPage {
            Menu {
                Button { copy(payload.directURL ?? "") } label: {
                    Label("Copy Direct Link", systemImage: "link")
                }
                Button { copy(payload.pageURL) } label: {
                    Label("Copy Download Page Link", systemImage: "safari")
                }
            } label: { label }
        } else {
            Button { copy(payload.hasDirect ? (payload.directURL ?? "") : payload.pageURL) } label: { label }
                .buttonStyle(.plain)
        }
    }

    // MARK: Behaviour

    private func copy(_ string: String) {
        UIPasteboard.general.string = string
        withAnimation(.easeOut(duration: 0.15)) { copied = true }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation(.easeOut(duration: 0.15)) { copied = false }
        }
    }

    private func directTapped() {
        if let s = payload.directURL, let url = URL(string: s) {
            UIApplication.shared.open(url)
        }
        if !payload.isForced { dismiss() }
    }

    private func pageTapped() {
        // Opens in the Grim browser tab via the same router the share sheet uses;
        // falls back to Safari if the URL can't be parsed.
        if let url = URL(string: payload.pageURL) {
            IncomingURLRouter.shared.openInBrowser(url)
        }
        if !payload.isForced { dismiss() }
    }

    // MARK: Helpers

    /// Renders **bold** markers (from the Gist editor's Bold button).
    private func markup(_ string: String) -> AttributedString {
        (try? AttributedString(
            markdown: string,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
        ?? AttributedString(string)
    }

    private static func appIcon() -> UIImage? {
        guard let icons   = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let files   = primary["CFBundleIconFiles"] as? [String],
              let name    = files.last else { return nil }
        return UIImage(named: name)
    }
}

// MARK: - UIApplication helper

private extension UIApplication {
    func topViewController() -> UIViewController? {
        guard let root = connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow })?.rootViewController
        else { return nil }
        return top(of: root)
    }

    private func top(of vc: UIViewController) -> UIViewController {
        if let nav = vc as? UINavigationController, let visible = nav.visibleViewController {
            return top(of: visible)
        }
        if let tab = vc as? UITabBarController, let selected = tab.selectedViewController {
            return top(of: selected)
        }
        if let presented = vc.presentedViewController {
            return top(of: presented)
        }
        return vc
    }
}