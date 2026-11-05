//
//  SwapIcon.swift
//  Grim
//
//  Created by rs on 05/11/2026.
//


//
//  SwapIconCatalog.swift
//  Choices for the centre page-swap button glyph, plus the custom-drawn
//  interactive Infinity shape. "Arrows" is the original icon.
//

import SwiftUI
import UIKit

// MARK: - Catalog

enum SwapIcon: String, Codable, CaseIterable, Identifiable, Sendable {
    case arrows, infinity, repeatIcon, rotate, sparkles, bolt, circles, plus

    var id: String { rawValue }

    var title: String {
        switch self {
        case .arrows:     return "Arrows"
        case .infinity:   return "Infinity"
        case .repeatIcon: return "Repeat"
        case .rotate:     return "Rotate"
        case .sparkles:   return "Sparkles"
        case .bolt:       return "Bolt"
        case .circles:    return "Circles"
        case .plus:       return "Plus"
        }
    }

    /// True for glyphs drawn by us instead of an SF Symbol.
    var isCustomShape: Bool { self == .infinity }

    /// SF Symbol name (Infinity is custom-drawn, so its symbol is only a fallback).
    var symbol: String {
        let name: String
        switch self {
        case .arrows:     name = "arrow.left.arrow.right"
        case .infinity:   name = "infinity"
        case .repeatIcon: name = "repeat"
        case .rotate:     name = "arrow.triangle.2.circlepath"
        case .sparkles:   name = "sparkles"
        case .bolt:       name = "bolt.fill"
        case .circles:    name = "circle.hexagongrid.fill"
        case .plus:       name = "plus"
        }
        return UIImage(systemName: name) == nil ? "arrow.left.arrow.right" : name
    }

    /// Only the arrows flip direction when the page changes.
    var rotatesWithPage: Bool { self == .arrows }
}

// MARK: - Shared glyph

/// The swap glyph, used by the classic pill, the flat styles, the live preview and the picker.
struct SwapGlyph: View {
    let icon: SwapIcon
    let page: TabPage
    var size: CGFloat = 18
    var weight: Font.Weight = .bold

    var body: some View {
        if icon.isCustomShape {
            InfinityGlyph(page: page, size: size, weight: weight)
        } else {
            Image(systemName: icon.symbol)
                .font(.system(size: size, weight: weight))
                .rotationEffect(.degrees(icon.rotatesWithPage && page == .secondary ? 180 : 0))
                .contentTransition(.symbolEffect(.replace.downUp))
        }
    }
}

// MARK: - Custom infinity shape

/// Lemniscate of Bernoulli, sampled into a smooth closed curve. It starts at the centre
/// crossing so a trace along it begins and ends in the middle.
struct InfinityShape: Shape {
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        let cx = r.midX, cy = r.midY
        let halfW = r.width / 2, halfH = r.height / 2
        let yNorm: CGFloat = 0.35355339   // max |sin·cos / (1+sin²)| so the curve fills the height
        let steps = 160
        var path = Path()
        for i in 0...steps {
            let t = .pi / 2 + (CGFloat(i) / CGFloat(steps)) * 2 * .pi
            let d = 1 + sin(t) * sin(t)
            let x = cx + halfW * cos(t) / d
            let y = cy + halfH * (sin(t) * cos(t) / d) / yNorm
            if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        return path
    }
}

/// A bright comet segment travelling along the infinity curve. `progress` runs 0 → 1 + tail.
struct InfinityTrace: Shape {
    var progress: CGFloat
    var tail: CGFloat = 0.3
    var inset: CGFloat = 0

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let to = min(progress, 1)
        let from = max(0, progress - tail)
        guard to > from else { return Path() }
        return InfinityShape(inset: inset).path(in: rect).trimmedPath(from: from, to: to)
    }
}

/// Interactive infinity glyph: a dim full curve, and a bright comet that races around it
/// every time the page flips (direction reverses per page) and when the glyph first appears.
struct InfinityGlyph: View {
    let page: TabPage
    var size: CGFloat = 18
    var weight: Font.Weight = .bold

    @State private var progress: CGFloat = 1.3

    private var line: CGFloat {
        switch weight {
        case .heavy, .black: return size * 0.17
        case .bold:          return size * 0.14
        default:             return size * 0.10
        }
    }

    var body: some View {
        let style = StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round)
        ZStack {
            InfinityShape(inset: line / 2)
                .stroke(.foreground, style: style)
                .opacity(0.55)
            InfinityTrace(progress: progress, inset: line / 2)
                .stroke(.foreground, style: style)
                .shadow(color: .white.opacity(0.6), radius: 3)
        }
        .frame(width: size * 1.6, height: size * 0.85)
        .scaleEffect(x: page == .secondary ? -1 : 1, y: 1)   // reverses the trace direction
        .onAppear { play() }
        .onChange(of: page) { _, _ in play() }
        .accessibilityHidden(true)
    }

    private func play() {
        progress = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
            withAnimation(.easeInOut(duration: 0.75)) { progress = 1.3 }
        }
    }
}

#Preview {
    HStack(spacing: 30) {
        SwapGlyph(icon: .infinity, page: .primary, size: 30)
        SwapGlyph(icon: .infinity, page: .secondary, size: 30)
    }
    .foregroundStyle(.white)
    .padding(40)
    .background(Color.black)
}