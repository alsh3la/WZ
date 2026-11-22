//
//  EdgePushUI.swift
//  Grim
//
//  Edge Push building blocks, cloned from the GitHub screen's card UI (GitHubUploaderView):
//  flat cards with a hairline border and a tap-to-collapse header, quiet grey wells, a solid
//  neutral primary button, outlined badges, chips, a thin progress bar and a staggered appear.
//  No gradients, shadows or bright fills. Uses the Menu tab's tokens (\.menuTokens) and
//  GitHubPressStyle for press feedback.
//

import SwiftUI

// MARK: - Card

struct EdgeCard<Trailing: View, Content: View>: View {
    @Environment(\.menuTokens) private var tokens

    let title: String
    let icon: String
    let tint: MenuAccentColors
    var subtitle: String?
    /// nil = always open.
    var collapsed: Binding<Bool>?
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    init(_ title: String, icon: String, tint: MenuAccentColors, subtitle: String? = nil,
         collapsed: Binding<Bool>? = nil,
         @ViewBuilder trailing: @escaping () -> Trailing,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.icon = icon; self.tint = tint; self.subtitle = subtitle
        self.collapsed = collapsed; self.trailing = trailing; self.content = content
    }

    private var isCollapsed: Bool { collapsed?.wrappedValue ?? false }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 18, style: .continuous) }

    private func toggle() {
        guard let collapsed else { return }
        withAnimation(.snappy(duration: 0.3)) { collapsed.wrappedValue.toggle() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button(action: toggle) {
                    HStack(spacing: 12) {
                        EdgeIconBadge(icon: icon, tint: tint)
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
                .allowsHitTesting(collapsed != nil)
                .accessibilityAddTraits(collapsed != nil ? .isButton : [])
                .accessibilityHint(collapsed == nil ? "" : (isCollapsed ? "Expands the card" : "Collapses the card"))

                trailing()

                if collapsed != nil {
                    Button(action: toggle) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(tokens.colors.chevron)
                            .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                            .frame(width: 24, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHidden(true)
                }
            }
            .padding(tokens.spacing.cardPadding)

            if !isCollapsed {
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
        .background(shape.fill(tokens.colors.groupBackground))
        .overlay(shape.strokeBorder(tokens.colors.divider, lineWidth: 0.5))
        .clipShape(shape)
        .sensoryFeedback(.selection, trigger: isCollapsed)
    }
}

extension EdgeCard where Trailing == EmptyView {
    init(_ title: String, icon: String, tint: MenuAccentColors, subtitle: String? = nil,
         collapsed: Binding<Bool>? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(title, icon: icon, tint: tint, subtitle: subtitle, collapsed: collapsed,
                  trailing: { EmptyView() }, content: content)
    }
}

// MARK: - Pieces

/// Neutral tile with a tinted symbol.
struct EdgeIconBadge: View {
    @Environment(\.menuTokens) private var tokens
    let icon: String
    let tint: MenuAccentColors

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: 15, weight: .medium))
            .foregroundColor(tint.foreground)
            .frame(width: 32, height: 32)
            .background(RoundedRectangle(cornerRadius: tokens.radii.iconBadge, style: .continuous)
                .fill(tokens.colors.divider.opacity(0.7)))
            .accessibilityHidden(true)
    }
}

enum EdgeButtonKind { case primary, secondary, destructive, success }

/// Full-width button label: primary = solid neutral fill, the rest = quiet wells.
struct EdgeActionLabel: View {
    @Environment(\.menuTokens) private var tokens
    let text: String
    var icon: String? = nil
    var kind: EdgeButtonKind = .primary
    var busy = false
    var disabled = false

    init(_ text: String, icon: String? = nil, kind: EdgeButtonKind = .primary,
         busy: Bool = false, disabled: Bool = false) {
        self.text = text; self.icon = icon; self.kind = kind; self.busy = busy; self.disabled = disabled
    }

    var body: some View {
        let c = tokens.colors
        let inactive = busy || disabled
        let well = c.divider.opacity(0.7)
        let (bg, fg): (Color, Color) = {
            if inactive { return (well, c.textSecondary) }
            switch kind {
            case .primary:     return (c.textPrimary, c.background)
            case .secondary:   return (well, c.textPrimary)
            case .destructive: return (well, c.destructive)
            case .success:     return (well, c.accents.teal.foreground)
            }
        }()
        return HStack(spacing: 8) {
            if busy { ProgressView().controlSize(.small).tint(fg) }
            else if let icon { Image(systemName: icon).font(.system(size: 14, weight: .semibold)) }
            Text(text).font(tokens.typography.title).lineLimit(1).minimumScaleFactor(0.8)
                .contentTransition(.opacity)
        }
        .foregroundColor(fg)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 13)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(bg))
        .animation(.snappy(duration: 0.2), value: inactive)
    }
}

/// Small capsule button (Copy, Paste, Refresh…). `active` shows a checkmark.
struct EdgeChip: View {
    @Environment(\.menuTokens) private var tokens
    let text: String
    let icon: String
    var active = false
    var activeText = "Copied"
    var loading = false
    let action: () -> Void

    init(_ text: String, icon: String, active: Bool = false, activeText: String = "Copied",
         loading: Bool = false, action: @escaping () -> Void) {
        self.text = text; self.icon = icon; self.active = active; self.activeText = activeText
        self.loading = loading; self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if loading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: active ? "checkmark" : icon)
                        .font(.system(size: 11, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                }
                Text(active ? activeText : text).font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule().fill(tokens.colors.divider.opacity(0.7)))
            .foregroundColor(active ? tokens.colors.accents.teal.foreground : tokens.colors.textPrimary)
            .animation(.snappy(duration: 0.2), value: active)
        }
        .buttonStyle(GitHubPressStyle())
        .disabled(loading)
    }
}

/// Outlined uppercase badge.
struct EdgeBadge: View {
    @Environment(\.menuTokens) private var tokens
    let text: String
    let colors: MenuAccentColors

    init(_ text: String, _ colors: MenuAccentColors) { self.text = text; self.colors = colors }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .bold))
            .tracking(0.4)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .foregroundColor(colors.foreground)
            .overlay(Capsule().strokeBorder(tokens.colors.divider, lineWidth: 1))
    }
}

struct EdgeStatusRow: View {
    @Environment(\.menuTokens) private var tokens
    let icon: String
    let color: Color
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundColor(color)
            Text(text).font(tokens.typography.subtitle).foregroundColor(tokens.colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .edgeWell()
        .transition(.opacity.combined(with: .offset(y: -4)))
    }
}

struct EdgeCaption: View {
    @Environment(\.menuTokens) private var tokens
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(tokens.typography.subtitle).foregroundColor(tokens.colors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct EdgeIconButton: View {
    @Environment(\.menuTokens) private var tokens
    let icon: String
    let label: String
    var loading = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if loading { ProgressView().controlSize(.mini) }
                else { Image(systemName: icon).font(.system(size: 13, weight: .semibold)) }
            }
            .foregroundColor(tokens.colors.textPrimary)
            .frame(width: 30, height: 30)
            .background(Circle().fill(tokens.colors.divider.opacity(0.7)))
        }
        .buttonStyle(GitHubPressStyle())
        .disabled(loading)
        .accessibilityLabel(label)
    }
}

/// Thin neutral progress bar.
struct EdgeProgressBar: View {
    @Environment(\.menuTokens) private var tokens
    let value: Double
    var failed = false

    var body: some View {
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
}

/// Labelled text field in a well.
struct EdgeField: View {
    @Environment(\.menuTokens) private var tokens
    let label: String
    let icon: String
    @Binding var text: String
    var placeholder = ""
    var keyboard: UIKeyboardType = .default
    var monospaced = true
    var onSubmit: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(tokens.colors.textSecondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(size: 11)).foregroundColor(tokens.colors.textSecondary)
                TextField("", text: $text,
                          prompt: Text(placeholder).foregroundColor(tokens.colors.textEyebrow))
                    .font(monospaced ? .system(.subheadline, design: .monospaced) : .subheadline)
                    .foregroundColor(tokens.colors.textPrimary)
                    .keyboardType(keyboard)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit { onSubmit?() }
            }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(tokens.colors.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear \(label)")
                .transition(.opacity)
            }
        }
        .padding(10)
        .edgeWell()
        .animation(.snappy(duration: 0.2), value: text.isEmpty)
    }
}

/// Small coloured dot for connection state (flat, no glow).
struct EdgeDot: View {
    let color: Color
    var body: some View { Circle().fill(color).frame(width: 7, height: 7) }
}

// MARK: - Modifiers

extension View {
    /// Quiet grey rounded background used for rows and fields.
    func edgeWell(cornerRadius: CGFloat = 12) -> some View {
        modifier(EdgeWellModifier(cornerRadius: cornerRadius))
    }

    /// Fade + rise on first appear, staggered by `index`.
    func edgeAppear(_ index: Int, shown: Bool) -> some View {
        opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 12)
            .animation(.smooth(duration: 0.45).delay(Double(index) * 0.04), value: shown)
    }
}

private struct EdgeWellModifier: ViewModifier {
    @Environment(\.menuTokens) private var tokens
    let cornerRadius: CGFloat
    func body(content: Content) -> some View {
        content.background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(tokens.colors.divider.opacity(0.7)))
    }
}
