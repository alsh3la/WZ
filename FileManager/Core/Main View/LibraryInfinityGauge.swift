//
//  LibraryInfinityGauge.swift
//  ∞ storage gauge + source switch at the top of the Library root.
//  Left loop = this device (arc = Library footprint), right loop = Google Drive (arc = Drive usage).
//  Tapping a side switches the Library between Device and Cloud; a comet runs through the
//  crossing from one loop to the other while the loops swap emphasis.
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
    private let line: CGFloat = 8

    /// Amber under 10% free, red under 5%. nil = plenty of space.
    private var warn: Color? {
        guard let f = freeFraction else { return nil }
        return f < 0.05 ? LibraryTheme.danger : (f < 0.10 ? Color(hex: 0xFFB65C) : nil)
    }
    private var deviceAccent: Color { warn ?? LibraryTheme.accent }
    private var deviceSoft: Color { warn ?? LibraryTheme.accentSoft }

    var body: some View {
        HStack(spacing: 6) {
            Button { onSelect(.device) } label: {
                sourceLabel(symbol: warn != nil ? "exclamationmark.triangle.fill" : "internaldrive.fill",
                            title: "Device", detail: warn != nil ? "\(freeText) free" : "\(usedText) used",
                            tint: deviceSoft, on: source == .device)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(source == .device ? .isSelected : [])

            loops

            Button { onSelect(.cloud) } label: {
                sourceLabel(symbol: "icloud.fill", title: "Cloud", detail: cloudDetail,
                            tint: LibraryCloudTheme.tint, on: source == .cloud)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(source == .cloud ? .isSelected : [])
        }
        .padding(.horizontal, 12).padding(.vertical, 12)
        .libraryCard(corner: 28)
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

    private var loops: some View {
        let cloud = source == .cloud
        let round = StrokeStyle(lineWidth: line, lineCap: .round)
        return ZStack {
            LibraryLoop(left: true)
                .stroke(Color.white.opacity(cloud ? 0.07 : 0.14), style: round)
            LibraryLoop(left: false)
                .stroke(Color.white.opacity(cloud ? 0.14 : 0.07), style: round)

            LibraryLoop(left: true)
                .trim(from: 0, to: drawn)
                .stroke(deviceAccent, style: round)
                .shadow(color: deviceAccent.opacity(cloud ? 0 : 0.6), radius: 6)
                .opacity(cloud ? 0.3 : 1)

            LibraryLoop(left: false)
                .trim(from: 0, to: cloudDrawn)
                .stroke(LibraryCloudTheme.tint, style: round)
                .shadow(color: LibraryCloudTheme.tint.opacity(cloud ? 0.6 : 0), radius: 6)
                .opacity(cloudFraction == nil ? 0 : (cloud ? 1 : 0.3))

            if !reduceMotion {
                LibraryInfinity()
                    .trim(from: phase, to: min(phase + 0.025, 1))
                    .stroke(cloud ? LibraryCloudTheme.tint : deviceSoft,
                            style: StrokeStyle(lineWidth: 4, lineCap: .round))
                // the switch comet: runs through the centre crossing to the other loop
                LibraryInfinity()
                    .trim(from: comet, to: min(comet + 0.12, 1))
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .shadow(color: cloud ? LibraryCloudTheme.tint : deviceAccent, radius: 8)
                    .opacity(cometOpacity)
            }
        }
        .animation(.smooth(duration: 0.5), value: cloud)
        .aspectRatio(120.0 / 70.0, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: 84)
        .padding(.vertical, 4)
        .accessibilityElement()
        .accessibilityLabel("Storage. \(warn != nil ? "Low storage. " : "")\(usedText) used on this device, \(freeText) free. \(source == .cloud ? "Showing Google Drive." : "Showing this device.")")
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

    private func sourceLabel(symbol: String, title: String, detail: String, tint: Color, on: Bool) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(on ? tint : LibraryTheme.secondary)
                .frame(width: 34, height: 34)
                .background(on ? LibraryTheme.tile : LibraryTheme.bar,
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(on ? tint.opacity(0.6) : Color.clear, lineWidth: 1)
                )
                .scaleEffect(on ? 1.08 : 0.94)
            VStack(spacing: 1) {
                Text(title).font(.system(size: 14, weight: .bold))
                    .foregroundColor(on ? .white : Color.white.opacity(0.7))
                Text(detail).font(.system(size: 12)).foregroundColor(LibraryTheme.secondary)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
        }
        .frame(width: 82, height: 84)
        .contentShape(Rectangle())
        .animation(.spring(duration: 0.5, bounce: 0.35), value: on)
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
