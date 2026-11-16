//
//  LibraryInfinityGauge.swift
//  Grim
//
//  ∞ Infinity badge (Orbit redesign).
//  Left loop = this device (arc = Library footprint), right loop = Google Drive (arc = Drive usage).
//  Layout: Local column · ∞ · Cloud column. Each column mirrors its loop and is the switch itself.
//  Tapping a loop or a segment switches source; a comet runs through the crossing to the other loop.
//  Public API is unchanged (same init as before), so LibraryView's call site keeps working.
//

import SwiftUI

/// Which storage the Library root is showing.
enum LibrarySource: String {
    case device, cloud
}

enum LibraryCloudTheme {
    static let tint = Color(hex: 0x63D3FF)
}

/// One half of the ∞ (left or right loop), starting and ending at the centre crossing.
struct LibraryLoop: Shape {
    var left: Bool

    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 120, sy = rect.height / 70
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }
        var path = Path()
        path.move(to: p(60, 35))
        if left {
            path.addCurve(to: p(12, 35), control1: p(46, 14), control2: p(12, 10))
            path.addCurve(to: p(60, 35), control1: p(12, 60), control2: p(46, 56))
        } else {
            path.addCurve(to: p(108, 35), control1: p(74, 14), control2: p(108, 10))
            path.addCurve(to: p(60, 35), control1: p(108, 60), control2: p(74, 56))
        }
        return path
    }
}

/// Both loops as one continuous path (used for the travelling pulse).
struct LibraryInfinity: Shape {
    func path(in rect: CGRect) -> Path {
        var p = LibraryLoop(left: true).path(in: rect)
        p.addPath(LibraryLoop(left: false).path(in: rect))
        return p
    }
}

struct LibraryInfinityGauge: View {
    let source: LibrarySource
    let usedFraction: Double
    let usedText: String
    let freeText: String
    var cloudFraction: Double? = nil          // nil = not signed in / unknown
    var cloudDetail: String = "Browse"
    var freeFraction: Double? = nil           // free space / device capacity; drives the low-storage colour
    var onSelect: (LibrarySource) -> Void

    @State private var drawn: CGFloat = 0
    @State private var cloudDrawn: CGFloat = 0
    @State private var phase: CGFloat = 0
    @State private var comet: CGFloat = 0.2
    @State private var cometOpacity: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var target: CGFloat { CGFloat(max(0.1, min(usedFraction, 1))) }
    private var cloudTarget: CGFloat { cloudFraction.map { CGFloat(max(0.06, min($0, 1))) } ?? 0 }
    private let line: CGFloat = 7

    /// Amber under 10% free, red under 5%. nil = plenty of space.
    private var warn: Color? {
        guard let f = freeFraction else { return nil }
        return f < 0.05 ? LibraryTheme.danger : (f < 0.10 ? Color(hex: 0xFFB65C) : nil)
    }
    private var deviceAccent: Color { warn ?? LibraryTheme.accent }
    private var deviceSoft: Color { warn ?? LibraryTheme.accentSoft }
    private var cloud: Bool { source == .cloud }
    private var activeTint: Color { cloud ? LibraryCloudTheme.tint : deviceAccent }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            column(.device)
            badge.frame(width: 104)
            column(.cloud)
        }
        .padding(.vertical, 6)
        .animation(.smooth(duration: 0.5), value: source)
        .sensoryFeedback(.impact(weight: .light), trigger: source)
        .onAppear {
            withAnimation(.easeOut(duration: 1.4)) { drawn = target; cloudDrawn = cloudTarget }
            if !reduceMotion {
                withAnimation(.linear(duration: 6).repeatForever(autoreverses: false)) { phase = 0.975 }
            }
        }
        .onChange(of: usedFraction) { _, _ in
            withAnimation(.easeOut(duration: 0.6)) { drawn = target }
        }
        .onChange(of: cloudFraction) { _, _ in
            withAnimation(.easeOut(duration: 0.8)) { cloudDrawn = cloudTarget }
        }
        .onChange(of: source) { _, new in fireComet(toCloud: new == .cloud) }
    }

    // MARK: ∞ badge

    private var badge: some View {
        let round = StrokeStyle(lineWidth: line, lineCap: .round)
        return ZStack {
            LibraryLoop(left: true)
                .stroke(Color.white.opacity(cloud ? 0.07 : 0.14), style: round)
            LibraryLoop(left: false)
                .stroke(Color.white.opacity(cloud ? 0.14 : 0.07), style: round)

            LibraryLoop(left: true)
                .trim(from: 0, to: drawn)
                .stroke(LinearGradient(colors: [deviceSoft, deviceAccent], startPoint: .leading, endPoint: .trailing),
                        style: round)
                .shadow(color: deviceAccent.opacity(cloud ? 0 : 0.7), radius: 7)
                .opacity(cloud ? 0.3 : 1)

            LibraryLoop(left: false)
                .trim(from: 0, to: cloudDrawn)
                .stroke(LibraryCloudTheme.tint, style: round)
                .shadow(color: LibraryCloudTheme.tint.opacity(cloud ? 0.7 : 0), radius: 7)
                .opacity(cloudFraction == nil ? 0 : (cloud ? 1 : 0.3))

            if !reduceMotion {
                LibraryInfinity()
                    .trim(from: phase, to: min(phase + 0.025, 1))
                    .stroke(cloud ? LibraryCloudTheme.tint : deviceSoft,
                            style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                // the switch comet: runs through the centre crossing to the other loop
                LibraryInfinity()
                    .trim(from: comet, to: min(comet + 0.12, 1))
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                    .shadow(color: activeTint, radius: 8)
                    .opacity(cometOpacity)
            }

            // the crossing: a small glowing core
            Circle()
                .fill(Color.white)
                .frame(width: 6, height: 6)
                .shadow(color: activeTint, radius: 6)
        }
        .aspectRatio(120.0 / 70.0, contentMode: .fit)
        .overlay {
            // each loop is its own hit area
            HStack(spacing: 0) {
                Color.clear.contentShape(Rectangle()).onTapGesture { onSelect(.device) }
                Color.clear.contentShape(Rectangle()).onTapGesture { onSelect(.cloud) }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Storage. \(warn != nil ? "Low storage. " : "")\(usedText) used on this device, \(freeText) free. \(cloud ? "Showing Google Drive." : "Showing this device.")")
    }

    // MARK: Local · ∞ · Cloud columns
    // Each column mirrors its loop: Local on the left, Cloud on the right. The whole column is the switch.

    private var cloudHeadline: String {
        switch cloudDetail {
        case "Sign in": return "Connect"
        case "Browse":  return "—"
        default:        return cloudDetail.replacingOccurrences(of: " used", with: "")
        }
    }

    private func caption(_ s: LibrarySource) -> String {
        if s == .cloud {
            if let f = cloudFraction { return "\(Int((f * 100).rounded()))% of quota" }
            return cloudDetail == "Sign in" ? "Google Drive" : "Loading…"
        }
        return warn != nil ? "Only \(freeText) free" : "\(freeText) free"
    }

    private func column(_ s: LibrarySource) -> some View {
        let on = source == s
        let isCloud = s == .cloud
        let tint = isCloud ? LibraryCloudTheme.tint : deviceAccent
        let symbol = isCloud ? "icloud.fill" : (warn != nil ? "exclamationmark.triangle.fill" : "iphone")
        return Button { onSelect(s) } label: {
            VStack(alignment: isCloud ? .trailing : .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: symbol).font(.system(size: 11, weight: .bold))
                    Text(isCloud ? "CLOUD" : "LOCAL").font(.system(size: 11, weight: .heavy)).tracking(1.2)
                    if on && !isCloud {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .heavy))
                    }
                }
                .foregroundColor(on ? tint : LibraryTheme.secondary)

                Text(isCloud ? cloudHeadline : usedText)
                    .font(.system(size: 21, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .contentTransition(.numericText())

                // both bars grow away from the ∞
                meter(isCloud ? (cloudFraction ?? 0) : usedFraction, tint: tint)
                    .scaleEffect(x: isCloud ? -1 : 1)

                Text(caption(s))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(LibraryTheme.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, alignment: isCloud ? .trailing : .leading)
            .opacity(on ? 1 : 0.42)
            .contentShape(Rectangle())
        }
        .buttonStyle(OrbitPressStyle())
        .animation(.smooth(duration: 0.35), value: on)
        .accessibilityLabel("\(isCloud ? "Cloud" : "Local"), \(isCloud ? cloudHeadline : usedText), \(caption(s))")
        .accessibilityHint(on && !isCloud ? "Opens storage details" : "Switches the Library to this storage")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func meter(_ f: Double, tint: Color) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0.6), tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(5, g.size.width * CGFloat(min(max(f, 0), 1))))
                    .shadow(color: tint.opacity(0.6), radius: 4)
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }

    /// Path order of `LibraryInfinity`: 0–0.5 = left loop, 0.5–1 = right loop.
    private func fireComet(toCloud: Bool) {
        guard !reduceMotion else { return }
        let from: CGFloat = toCloud ? 0.2 : 0.65
        let to: CGFloat = toCloud ? 0.65 : 0.2
        Task { @MainActor in
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { comet = from; cometOpacity = 1 }
            try? await Task.sleep(for: .milliseconds(40))
            withAnimation(.easeInOut(duration: 0.8)) { comet = to }
            try? await Task.sleep(for: .milliseconds(600))
            withAnimation(.easeOut(duration: 0.3)) { cometOpacity = 0 }
        }
    }
}

// MARK: - Storage numbers

extension LibraryStore {
    /// Total bytes of regular files under `dir` (hidden items such as .Trash are skipped).
    nonisolated static func footprint(of dir: URL) -> Int64 {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles]) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isRegularFile == true { total += Int64(v?.fileSize ?? 0) }
        }
        return total
    }

    /// Free space the system reports for this app's volume.
    nonisolated static func freeSpace() -> Int64 {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let v = try? docs.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    /// Total capacity of this app's volume.
    nonisolated static func totalSpace() -> Int64 {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let v = try? docs.resourceValues(forKeys: [.volumeTotalCapacityKey])
        return Int64(v?.volumeTotalCapacity ?? 0)
    }

    /// Number of visible items directly inside each folder.
    nonisolated static func childCounts(_ dirs: [URL]) -> [URL: Int] {
        var out: [URL: Int] = [:]
        for d in dirs {
            out[d] = (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil,
                                                                   options: [.skipsHiddenFiles]))?.count ?? 0
        }
        return out
    }
}
