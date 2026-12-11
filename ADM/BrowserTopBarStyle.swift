//
//  BrowserTopBarStyles.swift
//  Grim
//
//  Selectable designs for the browser's top bar (the address bar under the status bar).
//
//   1. Classic  – the current pill: favicon · host + dimmed path · reload · more
//   2. Compact  – slim one-line bar, host only, reload inside the pill
//   3. Glass    – floating frosted capsule: page title over host, progress runs around the edge
//   4. Centered – Safari-style centered host, the pill fills with the page load progress
//   5. Terminal – monospaced, square corners, coloured scheme / host / path
//
//  The style is stored in @AppStorage and picked in Browser Settings > Browsing > Top Bar
//  (one row that opens a page of live previews). BrowserDownloadView builds `BrowserTopBar` in `addressBar`.
//
//  Requires iOS 17+.
//

import SwiftUI

// MARK: - Style

enum BrowserTopBarStyle: String, CaseIterable, Identifiable {
    case classic, compact, glass, centered, terminal

    static let storageKey = "browser.topBarStyle"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic:  return "Classic"
        case .compact:  return "Compact"
        case .glass:    return "Glass"
        case .centered: return "Centered"
        case .terminal: return "Terminal"
        }
    }

    var subtitle: String {
        switch self {
        case .classic:  return "Favicon, host and dimmed path"
        case .compact:  return "Slim, host only"
        case .glass:    return "Floating, page title over host"
        case .centered: return "Centered host, fills as the page loads"
        case .terminal: return "Monospaced, colour-coded address"
        }
    }

    /// Styles that draw their own load progress. The others rely on the thin bar BrowserDownloadView
    /// puts under the top bar.
    var drawsOwnProgress: Bool { self == .glass || self == .centered }
}

// MARK: - Top bar

struct BrowserTopBar<MenuItems: View>: View {
    let style: BrowserTopBarStyle
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let pageTitle: String
    let host: String
    let rest: String
    let favicon: UIImage?
    let isPrivate: Bool
    let isInsecure: Bool
    let isLoading: Bool
    let progress: Double
    /// Shows the small cyan dot on the "…" button while downloads are running.
    let hasDownloads: Bool
    let onSubmit: () -> Void
    let onReload: () -> Void
    let menuItems: MenuItems

    init(
        style: BrowserTopBarStyle,
        text: Binding<String>,
        focused: FocusState<Bool>.Binding,
        pageTitle: String,
        host: String,
        rest: String,
        favicon: UIImage?,
        isPrivate: Bool,
        isInsecure: Bool,
        isLoading: Bool,
        progress: Double,
        hasDownloads: Bool,
        onSubmit: @escaping () -> Void,
        onReload: @escaping () -> Void,
        @ViewBuilder menuItems: () -> MenuItems
    ) {
        self.style = style
        self._text = text
        self.focused = focused
        self.pageTitle = pageTitle
        self.host = host
        self.rest = rest
        self.favicon = favicon
        self.isPrivate = isPrivate
        self.isInsecure = isInsecure
        self.isLoading = isLoading
        self.progress = progress
        self.hasDownloads = hasDownloads
        self.onSubmit = onSubmit
        self.onReload = onReload
        self.menuItems = menuItems()
    }

    private var isFocused: Bool { focused.wrappedValue }

    var body: some View {
        Group {
            switch style {
            case .classic:  classic
            case .compact:  compact
            case .glass:    glass
            case .centered: centered
            case .terminal: terminal
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: focused.wrappedValue)
        .animation(.easeInOut(duration: 0.2), value: isLoading)
    }

    // MARK: 1 · Classic

    private var classic: some View {
        HStack(spacing: 10) {
            HStack(spacing: 9) {
                leadingIcon().frame(width: 18)
                field(font: .system(size: 14, design: .monospaced)) {
                    HStack(spacing: 0) {
                        Text(host)
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundColor(Design.textPrimary)
                            .layoutPriority(1)
                        if !rest.isEmpty {
                            Text(rest)
                                .font(.system(size: 12, design: .rounded))
                                .foregroundColor(Design.textTertiary)
                                .truncationMode(.tail)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                clearOrBadge
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(Design.cardFill)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(border(Design.cardStroke), lineWidth: isFocused ? 1.5 : 1))
            .shadow(color: Design.cyan.opacity(isFocused ? 0.22 : 0), radius: 10, y: 2)
            .contentShape(Capsule())
            .onTapGesture { beginEditing() }

            trailing(side: 36)
        }
        .topBarChrome(top: 8, bottom: 10)
    }

    // MARK: 2 · Compact

    private var compact: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                leadingIcon(size: 14).frame(width: 16)
                field(font: .system(size: 13, design: .monospaced)) {
                    Text(host)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundColor(Design.textPrimary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isFocused {
                    clearOrBadge
                } else {
                    if isPrivate { privateBadge }
                    Button(action: onReload) {
                        Image(systemName: isLoading ? "xmark" : "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Design.textSecondary)
                            .frame(width: 24, height: 24)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(Design.cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(border(Design.cardStroke), lineWidth: isFocused ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onTapGesture { beginEditing() }

            if isFocused {
                cancelButton
            } else {
                moreMenu(side: 32, corner: 10).transition(.opacity)
            }
        }
        .topBarChrome(top: 4, bottom: 6, horizontal: 12)
    }

    // MARK: 3 · Glass

    private var glass: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 32, height: 32)
                    .overlay(leadingIcon(size: 17))

                field(font: .system(size: 15, design: .rounded)) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(pageTitle.isEmpty ? host : pageTitle)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundColor(Design.textPrimary)
                            .lineLimit(1)
                        Text(host)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(Design.textTertiary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                clearOrBadge
            }
            .padding(.horizontal, 10)
            .frame(height: 52)
            .background(.ultraThinMaterial, in: Capsule())
            .background(Capsule().fill(Color.white.opacity(0.04)))
            .overlay(Capsule().stroke(border(Color.white.opacity(0.12)), lineWidth: isFocused ? 1.5 : 1))
            // Load progress runs around the capsule's edge.
            .overlay {
                if isLoading && !isFocused {
                    Capsule()
                        .trim(from: 0, to: max(progress, 0.06))
                        .stroke(Design.signatureGradient, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .animation(.easeOut(duration: 0.2), value: progress)
                }
            }
            .shadow(color: .black.opacity(0.5), radius: 12, y: 5)
            .shadow(color: Design.cyan.opacity(isFocused ? 0.22 : 0), radius: 10, y: 2)
            .contentShape(Capsule())
            .onTapGesture { beginEditing() }

            trailing(side: 44, showsReload: false, glass: true)
        }
        .topBarChrome(top: 6, bottom: 10, hairline: false)
    }

    // MARK: 4 · Centered

    private var centered: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                leadingIcon().frame(width: 24)
                field(font: .system(size: 15, design: .rounded), idleAlignment: .center) {
                    HStack(spacing: 0) {
                        Text(host)
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .foregroundColor(Design.textPrimary)
                        if !rest.isEmpty {
                            Text(rest)
                                .font(.system(size: 12, design: .rounded))
                                .foregroundColor(Design.textTertiary)
                                .truncationMode(.tail)
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                if isFocused {
                    clearOrBadge.frame(minWidth: 24)
                } else {
                    Button(action: onReload) {
                        Image(systemName: isLoading ? "xmark" : "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Design.textSecondary)
                            .frame(width: 24, height: 24)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background(Design.cardFill)
            // The pill fills from the left as the page loads.
            .background(alignment: .leading) {
                GeometryReader { geo in
                    if isLoading && !isFocused {
                        Rectangle()
                            .fill(Design.cyan.opacity(0.18))
                            .frame(width: geo.size.width * max(progress, 0.06))
                            .animation(.easeOut(duration: 0.2), value: progress)
                    }
                }
            }
            .clipShape(Capsule())
            .overlay(Capsule().stroke(border(Design.cardStroke), lineWidth: isFocused ? 1.5 : 1))
            .contentShape(Capsule())
            .onTapGesture { beginEditing() }

            if isFocused {
                cancelButton
            } else {
                moreMenu(side: 38).transition(.opacity)
            }
        }
        .topBarChrome(top: 8, bottom: 10)
    }

    // MARK: 5 · Terminal

    private var terminal: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Text(isInsecure && !isFocused ? "!" : "›")
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .foregroundColor(isInsecure && !isFocused ? .orange : Design.cyan)
                    .frame(width: 12)

                field(font: .system(size: 13, design: .monospaced)) {
                    Text("\(Text(isInsecure ? "http://" : "https://").foregroundColor(Design.textTertiary))\(Text(host).foregroundColor(Design.cyan))\(Text(rest).foregroundColor(Design.textTertiary))")
                        .font(.system(size: 13, design: .monospaced))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                clearOrBadge
            }
            .padding(.horizontal, 11)
            .frame(height: 38)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(border(Design.cyan.opacity(0.35)), lineWidth: isFocused ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .onTapGesture { beginEditing() }

            trailing(side: 38, corner: 8)
        }
        .topBarChrome(top: 7, bottom: 9, horizontal: 12)
    }

    // MARK: Shared pieces

    private func beginEditing() {
        if !isFocused { focused.wrappedValue = true }
    }

    private func border(_ idle: Color) -> AnyShapeStyle {
        if isFocused { return AnyShapeStyle(Design.signatureGradient) }
        if isPrivate { return AnyShapeStyle(Design.sky.opacity(0.35)) }
        return AnyShapeStyle(idle)
    }

    /// The address text field. While idle it is invisible and `idle` is drawn over it
    /// (touches fall through to the pill's tap gesture, which focuses the field).
    private func field<Idle: View>(
        font: Font,
        idleAlignment: Alignment = .leading,
        @ViewBuilder idle: () -> Idle
    ) -> some View {
        let idleView = idle()
        return ZStack(alignment: .leading) {
            TextField("Search or enter address", text: $text)
                .focused(focused)
                .font(font)
                .foregroundColor(Design.textPrimary)
                .tint(Design.cyan)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.webSearch)
                .submitLabel(.go)
                .onSubmit { onSubmit() }
                .opacity(isFocused ? 1 : 0)
                .allowsHitTesting(isFocused)

            if !isFocused {
                idleView
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: idleAlignment)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
    }

    @ViewBuilder
    private func leadingIcon(size: CGFloat = 16) -> some View {
        if isFocused {
            Image(systemName: "magnifyingglass")
                .font(.system(size: size * 0.75, weight: .semibold))
                .foregroundColor(Design.cyan)
        } else if let favicon {
            Image(uiImage: favicon)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
        } else if isPrivate {
            Image(systemName: "eyeglasses")
                .font(.system(size: size * 0.75, weight: .semibold))
                .foregroundColor(Design.sky)
        } else if isInsecure {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: size * 0.7, weight: .semibold))
                .foregroundColor(.orange)
        } else {
            Image(systemName: "lock.fill")
                .font(.system(size: size * 0.7, weight: .semibold))
                .foregroundColor(Design.textTertiary)
        }
    }

    private var privateBadge: some View {
        Text("PRIVATE")
            .font(.system(size: 8, weight: .bold, design: .monospaced))
            .tracking(0.8)
            .foregroundColor(Design.sky)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Design.sky.opacity(0.14))
            .clipShape(Capsule())
    }

    /// ✕ while editing text, PRIVATE badge while idle in a private tab.
    @ViewBuilder
    private var clearOrBadge: some View {
        if isFocused && !text.isEmpty {
            Button { text = "" } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundColor(Design.textTertiary)
            }
            .buttonStyle(.plain)
            .transition(.scale.combined(with: .opacity))
        } else if !isFocused && isPrivate {
            privateBadge
        }
    }

    private var cancelButton: some View {
        Button("Cancel") { focused.wrappedValue = false }
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .foregroundColor(Design.cyan)
            .transition(.move(edge: .trailing).combined(with: .opacity))
    }

    /// Right side of the bar: Cancel while editing, otherwise reload + "…".
    @ViewBuilder
    private func trailing(side: CGFloat, corner: CGFloat? = nil,
                          showsReload: Bool = true, glass: Bool = false) -> some View {
        if isFocused {
            cancelButton
        } else {
            HStack(spacing: 8) {
                if showsReload {
                    chromeButton(isLoading ? "xmark" : "arrow.clockwise", side: side, corner: corner,
                                 glass: glass, action: onReload)
                }
                moreMenu(side: side, corner: corner, glass: glass)
            }
            .transition(.opacity)
        }
    }

    private func chromeButton(_ symbol: String, side: CGFloat, corner: CGFloat?, glass: Bool = false,
                              action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner ?? side / 2, style: .continuous)
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: side * 0.36, weight: .semibold))
                .foregroundColor(Design.textSecondary)
                .frame(width: side, height: side)
                .background(glass ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Design.cardFill), in: shape)
                .overlay(shape.stroke(glass ? Color.white.opacity(0.12) : Design.cardStroke, lineWidth: 1))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
    }

    private func moreMenu(side: CGFloat, corner: CGFloat? = nil, glass: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner ?? side / 2, style: .continuous)
        return Menu {
            menuItems
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: side * 0.39, weight: .bold))
                .foregroundColor(Design.textSecondary)
                .frame(width: side, height: side)
                .background(glass ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Design.cardFill), in: shape)
                .overlay(shape.stroke(glass ? Color.white.opacity(0.12) : Design.cardStroke, lineWidth: 1))
                .contentShape(shape)
                .overlay(alignment: .topTrailing) {
                    if hasDownloads {
                        Circle().fill(Design.cyan).frame(width: 7, height: 7)
                    }
                }
        }
    }
}

// MARK: - Container

private extension View {
    /// Solid black strip so the bar blends with the status bar, with an optional hairline under it.
    func topBarChrome(top: CGFloat, bottom: CGFloat, horizontal: CGFloat = 14, hairline: Bool = true) -> some View {
        self
            .padding(.horizontal, horizontal)
            .padding(.top, top)
            .padding(.bottom, bottom)
            .background(Color.black)
            .overlay(alignment: .bottom) {
                if hairline { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1) }
            }
    }
}

// MARK: - Settings: one row + a page with the styles

/// The single "Top Bar" row for Browser Settings. Opens `BrowserTopBarPage`.
struct BrowserTopBarSettingsRow: View {
    @AppStorage(BrowserTopBarStyle.storageKey) private var raw = BrowserTopBarStyle.classic.rawValue

    private var current: BrowserTopBarStyle { BrowserTopBarStyle(rawValue: raw) ?? .classic }

    var body: some View {
        NavigationLink {
            BrowserTopBarPage()
        } label: {
            BSNavRow(symbol: "rectangle.topthird.inset.filled", color: BS.purple,
                     title: "Top Bar", subtitle: current.title)
        }
        .buttonStyle(BSRowButtonStyle())
    }
}

/// All styles with live previews. Tap one to switch; it applies right away.
struct BrowserTopBarPage: View {
    @AppStorage(BrowserTopBarStyle.storageKey) private var raw = BrowserTopBarStyle.classic.rawValue
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        BSScreen(
            eyebrow: "BROWSER · APPEARANCE",
            title: "Top Bar",
            onBack: { dismiss() }
        ) {
            BSSection(title: "Style", footer: "Changes how the address bar looks. Applies right away.") {
                ForEach(Array(BrowserTopBarStyle.allCases.enumerated()), id: \.element) { index, style in
                    if index > 0 { BSDivider() }
                    row(style)
                }
            }
        }
    }

    private func row(_ style: BrowserTopBarStyle) -> some View {
        let selected = raw == style.rawValue
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            raw = style.rawValue
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(style.title)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundColor(.white)
                        Text(style.subtitle)
                            .font(.system(size: 12))
                            .foregroundColor(BS.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22))
                        .foregroundColor(selected ? BS.link : BS.tertiary)
                }

                TopBarPreview(style: style)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(selected ? BS.link : BS.cardStroke, lineWidth: selected ? 1.5 : 1)
                    )
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(BSRowButtonStyle())
    }
}

/// A real, non-interactive `BrowserTopBar` with sample data.
private struct TopBarPreview: View {
    let style: BrowserTopBarStyle
    @State private var text = "github.com/anthropics"
    @FocusState private var focused: Bool

    var body: some View {
        BrowserTopBar(
            style: style,
            text: $text,
            focused: $focused,
            pageTitle: "Anthropic · GitHub",
            host: "github.com",
            rest: "/anthropics",
            favicon: nil,
            isPrivate: false,
            isInsecure: false,
            isLoading: style.drawsOwnProgress,   // shows the progress treatment of Glass / Centered
            progress: 0.6,
            hasDownloads: false,
            onSubmit: {},
            onReload: {}
        ) {
            Button("Preview") {}
        }
        .allowsHitTesting(false)
    }
}
