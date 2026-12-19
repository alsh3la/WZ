//
//  LibraryOrbitDesign.swift
//  Grim
//
//  "Orbit" — the File Manager design system.
//  Glass surfaces (UIKit blur), hero header, path bar, search bar, filter bar,
//  file row / card, selection dock, empty state, collapsing compact title.
//
//  Every type is prefixed `Orbit` so nothing collides with existing Library* types.
//

import SwiftUI
import UIKit

// MARK: - Tokens

enum Orbit {
    static let radius: CGFloat = 24
    static let rowRadius: CGFloat = 20
    static let hairline = Color.white.opacity(0.08)
    static let spring = Animation.spring(duration: 0.5, bounce: 0.28)

    static func tint(_ source: LibrarySource) -> Color {
        source == .cloud ? LibraryCloudTheme.tint : LibraryTheme.accent
    }
}

// MARK: - UIKit blur

/// Real UIVisualEffectView blur (crisper and cheaper than stacking SwiftUI materials on a custom background image).
struct OrbitBlur: UIViewRepresentable {
    var style: UIBlurEffect.Style = .systemUltraThinMaterialDark

    func makeUIView(context: Context) -> UIVisualEffectView {
        let v = UIVisualEffectView(effect: UIBlurEffect(style: style))
        v.isUserInteractionEnabled = false
        return v
    }

    func updateUIView(_ v: UIVisualEffectView, context: Context) {
        v.effect = UIBlurEffect(style: style)
    }
}

// MARK: - Glass surface

private struct OrbitGlassStyle: ViewModifier {
    let corner: CGFloat
    var tint: Color?
    @Environment(\.libraryCardOpacity) private var opacity

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        content
            .background {
                ZStack {
                    OrbitBlur()
                    shape.fill(LibraryTheme.card.opacity(0.55 * opacity))
                    if let tint {
                        shape.fill(LinearGradient(colors: [tint.opacity(0.14), .clear],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                }
                .clipShape(shape)
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.03),
                                            (tint ?? .white).opacity(0.12)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 1)
            }
    }
}

extension View {
    func orbitGlass(corner: CGFloat = Orbit.radius, tint: Color? = nil) -> some View {
        modifier(OrbitGlassStyle(corner: corner, tint: tint))
    }
}

// MARK: - Press style

struct OrbitPressStyle: ButtonStyle {
    var scale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.45), value: configuration.isPressed)
    }
}

// MARK: - Row surface (List row background)

struct OrbitRowSurface: View {
    var selected = false
    @Environment(\.libraryCardOpacity) private var opacity

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Orbit.rowRadius, style: .continuous)
        shape.fill(LibraryTheme.card.opacity(opacity))
            .overlay(shape.fill(LinearGradient(colors: [Color.white.opacity(0.035), .clear],
                                               startPoint: .top, endPoint: .bottom)))
            .overlay(shape.strokeBorder(selected ? LibraryTheme.accent.opacity(0.85) : Orbit.hairline,
                                        lineWidth: selected ? 1.5 : 1))
            .padding(.horizontal, 14)
            .padding(.vertical, 3)
            .animation(.smooth(duration: 0.2), value: selected)
    }
}

// MARK: - Small pieces

struct OrbitCircleIcon: View {
    let symbol: String
    var tint: Color? = nil

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .bold))
            .foregroundColor(.white)
            .frame(width: 36, height: 36)
            .background(Circle().fill(Color.white.opacity(0.06)))
            .background(OrbitBlur().clipShape(Circle()))
            .overlay(Circle().strokeBorder((tint ?? .white).opacity(tint == nil ? 0.12 : 0.5), lineWidth: 1))
    }
}

struct OrbitCheck: View {
    let on: Bool

    var body: some View {
        ZStack {
            Circle().strokeBorder(on ? Color.clear : Color.white.opacity(0.35), lineWidth: 1.5)
            if on {
                Circle().fill(LibraryTheme.accent)
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundColor(.white)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(width: 24, height: 24)
        .animation(.spring(duration: 0.3, bounce: 0.5), value: on)
        .accessibilityHidden(true)
    }
}

enum OrbitExt {
    static func label(_ u: URL) -> String? {
        let e = u.pathExtension
        return e.isEmpty ? nil : String(e.uppercased().prefix(4))
    }
}

struct OrbitExtBadge: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .heavy, design: .monospaced))
            .foregroundColor(tint)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(Capsule().fill(tint.opacity(0.14)))
            .overlay(Capsule().strokeBorder(tint.opacity(0.3), lineWidth: 1))
    }
}

// MARK: - Hero header

struct OrbitMetric: Hashable {
    let symbol: String
    let value: String
    let label: String
}

struct OrbitHero: View {
    var eyebrow: String? = nil
    var weatherSymbol: String? = nil
    var weatherText: String? = nil
    let title: String
    let summary: String
    var metrics: [OrbitMetric] = []
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let eyebrow {
                HStack(spacing: 6) {
                    Circle().fill(tint).frame(width: 6, height: 6).shadow(color: tint, radius: 4)
                    Text(eyebrow.uppercased()).tracking(1.4)
                    if let weatherSymbol, let weatherText {
                        Text("·")
                        Image(systemName: weatherSymbol).symbolRenderingMode(.multicolor)
                        Text(weatherText)
                    }
                }
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(LibraryTheme.secondary)
                .lineLimit(1)
            }

            Text(title)
                .font(.system(size: 40, weight: .heavy, design: .rounded))
                .foregroundStyle(LinearGradient(colors: [.white, .white.opacity(0.7)],
                                                startPoint: .top, endPoint: .bottom))
                .lineLimit(1).minimumScaleFactor(0.5)
                .id(title)
                .transition(.blurReplace)

            if metrics.isEmpty {
                summaryLine
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { ForEach(metrics, id: \.self) { chip($0) } }
                    summaryLine
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.smooth(duration: 0.45), value: title)
    }

    private var summaryLine: some View {
        Text(summary)
            .font(.system(size: 14, weight: .medium))
            .foregroundColor(LibraryTheme.secondary)
            .lineLimit(1)
    }

    private func chip(_ m: OrbitMetric) -> some View {
        HStack(spacing: 5) {
            Image(systemName: m.symbol).font(.system(size: 11, weight: .bold)).foregroundColor(tint)
            Text(m.value).font(.system(size: 13, weight: .bold, design: .rounded)).monospacedDigit()
                .foregroundColor(.white)
                .contentTransition(.numericText())
            Text(m.label).font(.system(size: 12, weight: .medium)).foregroundColor(LibraryTheme.secondary)
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .overlay(Capsule().strokeBorder(Orbit.hairline, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Path bar (classic breadcrumb look)

/// "● ~/Documents/Movies/2024" (local) or "● ☁ Drive/Projects" (cloud).
/// Every crumb is tappable and pops straight back to that level. `onPop(n)` pops n levels.
struct OrbitPathBar: View {
    let rootSymbol: String
    let rootTitle: String
    let components: [String]
    let count: Int
    let tint: Color
    var pinned = false
    var onPop: ((Int) -> Void)? = nil

    private var isCloud: Bool { rootSymbol == "icloud.fill" }
    private var currentTint: Color { isCloud ? tint : LibraryTheme.accentSoft }

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(tint).frame(width: 8, height: 8)
                .shadow(color: tint, radius: 5)
                .padding(.leading, 4)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        if isCloud {
                            Image(systemName: rootSymbol)
                                .font(.system(size: 11)).foregroundColor(LibraryTheme.secondary)
                                .padding(.trailing, 4)
                        } else {
                            Text("~/").font(.system(size: 13, design: .monospaced))
                                .foregroundColor(LibraryTheme.secondary)
                        }
                        crumb(rootTitle, depth: 0)
                        ForEach(Array(components.enumerated()), id: \.offset) { i, name in
                            Text("/").font(.system(size: 13, design: .monospaced))
                                .foregroundColor(LibraryTheme.secondary)
                            crumb(name, depth: i + 1)
                        }
                        Color.clear.frame(width: 1, height: 1).id("end")
                    }
                }
                .onAppear { proxy.scrollTo("end", anchor: .trailing) }
                .onChange(of: components) { _, _ in proxy.scrollTo("end", anchor: .trailing) }
            }
            if pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10))
                    .foregroundColor(LibraryTheme.accentSoft)
                    .accessibilityLabel("This folder has its own view and sort settings")
            }
            Text("\(count) item\(count == 1 ? "" : "s")")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(LibraryTheme.secondary)
                .fixedSize()
                .padding(.trailing, 4)
        }
        .frame(height: 38)
    }

    private func crumb(_ name: String, depth: Int) -> some View {
        let current = depth == components.count
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onPop?(components.count - depth)
        } label: {
            Text(name)
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(current ? currentTint : LibraryTheme.secondary)
                .padding(.horizontal, 6).frame(minHeight: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(current || onPop == nil)
        .accessibilityLabel(current ? "Current folder \(name)" : "Go to \(name)")
    }
}

// MARK: - Folder icon

extension LibraryEntry {
    /// Symbol drawn on the folder's front panel (nil for a plain folder).
    var folderGlyph: String? { icon == LibraryKind.folder.icon ? nil : icon }
}

/// Back panel with a tab (two rounded rects, filled as one shape).
struct OrbitFolderBack: Shape {
    func path(in r: CGRect) -> Path {
        let rad = r.width * 0.12
        var p = Path()
        p.addRoundedRect(in: CGRect(x: r.minX, y: r.minY, width: r.width * 0.46, height: r.height * 0.32),
                         cornerSize: CGSize(width: rad * 0.8, height: rad * 0.8), style: .continuous)
        p.addRoundedRect(in: CGRect(x: r.minX, y: r.minY + r.height * 0.13, width: r.width, height: r.height * 0.87),
                         cornerSize: CGSize(width: rad, height: rad), style: .continuous)
        return p
    }
}

/// Drawn folder: tinted back with tab, a paper sheet peeking out, glossy front with the folder's symbol.
struct OrbitFolderIcon: View {
    let tint: Color
    var symbol: String? = nil
    var side: CGFloat = 50

    var body: some View {
        let w = side, h = side * 0.82
        ZStack(alignment: .bottom) {
            OrbitFolderBack()
                .fill(LinearGradient(colors: [tint.opacity(0.62), tint.opacity(0.32)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: w, height: h)

            RoundedRectangle(cornerRadius: side * 0.05, style: .continuous)
                .fill(LinearGradient(colors: [Color.white.opacity(0.95), Color.white.opacity(0.7)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: w * 0.78, height: h * 0.55)
                .offset(y: -h * 0.3)
                .rotationEffect(.degrees(-3))

            RoundedRectangle(cornerRadius: side * 0.14, style: .continuous)
                .fill(LinearGradient(colors: [tint, tint.opacity(0.72)], startPoint: .top, endPoint: .bottom))
                .overlay(
                    RoundedRectangle(cornerRadius: side * 0.14, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [Color.white.opacity(0.55), .clear],
                                                     startPoint: .top, endPoint: .center),
                                      lineWidth: max(1, side * 0.02))
                )
                .overlay {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: side * 0.27, weight: .bold))
                            .foregroundColor(.white.opacity(0.95))
                            .shadow(color: .black.opacity(0.25), radius: side * 0.03, y: side * 0.02)
                            .offset(y: side * 0.02)
                    }
                }
                .frame(width: w, height: h * 0.72)
                .shadow(color: tint.opacity(0.45), radius: side * 0.1, y: side * 0.05)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

// MARK: - Search bar

struct OrbitSearchBar: View {
    @Binding var query: String
    @Binding var focused: Bool
    let prompt: String
    var tint: Color = LibraryTheme.accent
    /// Non-nil: shows a List/Grid toggle while the field is empty.
    var mode: Binding<LibraryViewMode>? = nil
    var onSubmit: () -> Void = {}

    @FocusState private var focus: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(focus ? tint : LibraryTheme.secondary)
                .symbolEffect(.bounce, value: focus)

            TextField("", text: $query, prompt: Text(prompt).foregroundColor(LibraryTheme.secondary))
                .foregroundColor(.white)
                .tint(tint)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus)
                .submitLabel(.search)
                .onSubmit(onSubmit)

            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(LibraryTheme.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .transition(.scale.combined(with: .opacity))
            } else if let mode {
                Rectangle().fill(Orbit.hairline).frame(width: 1, height: 20)
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.smooth(duration: 0.3)) {
                        mode.wrappedValue = mode.wrappedValue == .list ? .grid : .list
                    }
                } label: {
                    Image(systemName: mode.wrappedValue == .list ? "square.grid.2x2" : "list.bullet")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 30, height: 30)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode.wrappedValue == .list ? "Show as grid" : "Show as list")
            }
        }
        .padding(.leading, 16).padding(.trailing, 10)
        .frame(height: 50)
        .orbitGlass(corner: 25, tint: focus ? tint : nil)
        .overlay(RoundedRectangle(cornerRadius: 25, style: .continuous)
            .strokeBorder(tint.opacity(focus ? 0.6 : 0), lineWidth: 1))
        .animation(.smooth(duration: 0.25), value: focus)
        .animation(.smooth(duration: 0.2), value: query.isEmpty)
        .onChange(of: focus) { _, v in if focused != v { focused = v } }
        .onChange(of: focused) { _, v in if focus != v { focus = v } }
    }
}

// MARK: - Filter bar (sliding selection pill)

struct OrbitFilterBar: View {
    @Binding var filter: LibraryFilter
    var tint: Color = LibraryTheme.accent
    @Namespace private var ns

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(LibraryFilter.allCases) { f in
                    let on = filter == f
                    Button {
                        guard !on else { return }
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(Orbit.spring) { filter = f }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: f.icon)
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(on ? tint : LibraryTheme.secondary)
                            Text(f.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(on ? .white : LibraryTheme.secondary)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background {
                            if on {
                                Capsule().fill(tint.opacity(0.2))
                                    .overlay(Capsule().strokeBorder(tint.opacity(0.55), lineWidth: 1))
                                    .matchedGeometryEffect(id: "filter", in: ns)
                            } else {
                                Capsule().fill(Color.white.opacity(0.04))
                                    .overlay(Capsule().strokeBorder(Orbit.hairline, lineWidth: 1))
                            }
                        }
                    }
                    .buttonStyle(OrbitPressStyle(scale: 0.94))
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
        }
    }
}

// MARK: - File row (list)

struct OrbitFileRow: View {
    let entry: LibraryEntry
    let subtitle: String
    var selecting = false
    var selected = false

    var body: some View {
        HStack(spacing: 14) {
            if selecting {
                OrbitCheck(on: selected).transition(.scale.combined(with: .opacity))
            }
            LibraryTile(entry: entry, side: 50, iconSize: 20, corner: 15)
                .shadow(color: entry.tint.opacity(0.22), radius: 8, y: 3)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    Circle().fill(entry.tint).frame(width: 5, height: 5)
                    Text(subtitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(LibraryTheme.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if !selecting { trailing }
        }
        .contentShape(Rectangle())
        .animation(.smooth(duration: 0.2), value: selecting)
    }

    @ViewBuilder
    private var trailing: some View {
        if entry.isDirectory {
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(LibraryTheme.chevron)
        } else if let ext = OrbitExt.label(entry.url) {
            OrbitExtBadge(text: ext, tint: LibraryFileType.quick(entry.url).color)
        }
    }
}

// MARK: - File card (grid)

struct OrbitFileCard: View {
    let entry: LibraryEntry
    let subtitle: String
    var selecting = false
    var selected = false
    @Environment(\.libraryCardOpacity) private var opacity

    private var media: Bool { entry.kind == .image || entry.kind == .video }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            preview
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(2, reservesSpace: true)
                Text(subtitle)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(LibraryTheme.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 4)
        }
        .padding(8).padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(shape.fill(LibraryTheme.card.opacity(opacity)))
        .overlay(shape.strokeBorder(selected ? LibraryTheme.accent : Orbit.hairline, lineWidth: selected ? 2 : 1))
        .overlay(alignment: .topTrailing) {
            if selecting {
                OrbitCheck(on: selected)
                    .background(Circle().fill(Color.black.opacity(0.45)).padding(-2))
                    .padding(14)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .contentShape(shape)
        .animation(.smooth(duration: 0.2), value: selected)
    }

    @ViewBuilder
    private var preview: some View {
        if entry.isDirectory {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    ZStack {
                        RadialGradient(colors: [entry.tint.opacity(0.24), entry.tint.opacity(0.04)],
                                       center: .center, startRadius: 4, endRadius: 110)
                        OrbitFolderIcon(tint: entry.tint, symbol: entry.folderGlyph, side: 86)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else if entry.kind == .video {
            // Drag sideways to scrub through the video (LibraryVideoScrub.swift).
            LibraryScrubbableVideoTile(entry: entry, corner: 16, enabled: !selecting)
        } else if media {
            LibraryTile(entry: entry, iconSize: 32, corner: 16)
        } else {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    let type = LibraryFileType.quick(entry.url)
                    ZStack {
                        RadialGradient(colors: [type.color.opacity(0.22), type.color.opacity(0.04)],
                                       center: .center, startRadius: 4, endRadius: 110)
                        LibraryTile(entry: entry, side: 84)
                            .shadow(color: type.color.opacity(0.35), radius: 12, y: 5)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if !entry.isDirectory, let ext = OrbitExt.label(entry.url) {
                        OrbitExtBadge(text: ext, tint: LibraryFileType.quick(entry.url).color).padding(8)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

// MARK: - Selection dock item

struct OrbitDockItem: View {
    let symbol: String
    let title: String
    var color: Color = .white

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium))
            Text(title).font(.system(size: 10, weight: .semibold)).lineLimit(1)
        }
        .foregroundColor(color)
        .frame(maxWidth: .infinity)
        .frame(height: 50)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.06)))
        .contentShape(Rectangle())
    }
}

// MARK: - Countdown ring (undo toast)

struct OrbitCountdownRing: View {
    let seconds: Double
    let tint: Color
    @State private var left: CGFloat = 1

    var body: some View {
        Circle()
            .trim(from: 0, to: left)
            .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .onAppear { withAnimation(.linear(duration: seconds)) { left = 0 } }
    }
}

// MARK: - Empty state

struct OrbitEmptyState: View {
    let symbol: String
    let title: String
    var detail: String? = nil
    var tint: Color = LibraryTheme.accent

    @State private var spin: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                LibraryInfinity()
                    .stroke(tint.opacity(0.12), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                if !reduceMotion {
                    LibraryInfinity()
                        .trim(from: spin, to: min(spin + 0.08, 1))
                        .stroke(tint.opacity(0.65), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .shadow(color: tint, radius: 6)
                }
                LibraryIconTile(symbol: symbol, side: 50)
            }
            .frame(width: 170, height: 99)
            Text(title).font(.system(size: 18, weight: .bold, design: .rounded)).foregroundColor(.white)
            if let detail {
                Text(detail).font(.subheadline).foregroundColor(LibraryTheme.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 4).repeatForever(autoreverses: false)) { spin = 0.92 }
        }
    }
}

// MARK: - Collapsing header (compact title + top fade)

/// Kept out of the folder view's state: only the compact title / fade observe it,
/// so scrolling never re-renders the file list.
@MainActor
final class OrbitHeaderState: ObservableObject {
    @Published private(set) var collapsed = false

    func update(_ offset: CGFloat) {
        let c = offset > 150
        if c != collapsed { collapsed = c }
    }
}

struct OrbitCompactTitle: View {
    @ObservedObject var state: OrbitHeaderState
    let title: String
    let tint: Color

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(tint).frame(width: 6, height: 6).shadow(color: tint, radius: 4)
            Text(title)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
        }
        .opacity(state.collapsed ? 1 : 0)
        .offset(y: state.collapsed ? 0 : 8)
        .animation(.smooth(duration: 0.25), value: state.collapsed)
        .allowsHitTesting(false)
        .accessibilityHidden(!state.collapsed)
    }
}

struct OrbitTopFade: View {
    @ObservedObject var state: OrbitHeaderState

    var body: some View {
        LinearGradient(colors: [Color.black.opacity(0.92), Color.black.opacity(0.55), .clear],
                       startPoint: .top, endPoint: .bottom)
            .opacity(state.collapsed ? 1 : 0)
            .animation(.smooth(duration: 0.3), value: state.collapsed)
            .allowsHitTesting(false)
    }
}
