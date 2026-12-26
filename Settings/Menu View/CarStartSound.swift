//
//  CarStartSound.swift
//  Menu tab: Car > Start sound.
//
//  Your own sound for the start of the car, in place of the spoken welcome. This iPhone cuts out the part you
//  choose, and the car keeps it, so it plays before this iPhone is connected (StartSound.java there).
//

import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

nonisolated enum CarStartSound {
    /// The car ends the sound here, with a fade over the last moment.
    static let longest = 15.0
    static let fade = 1.5

    struct Unreadable: Error {}

    /// A copy of a chosen file, because the original may only be read for a moment.
    struct Source: Sendable, Equatable {
        let url: URL
        let name: String
        let seconds: Double
        var lastStart: Double { max(0, seconds - longest) }
    }

    static func open(_ picked: URL) async throws -> Source {
        let opened = picked.startAccessingSecurityScopedResource()
        defer { if opened { picked.stopAccessingSecurityScopedResource() } }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("car-start-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent(picked.lastPathComponent)
        do {
            // Off the main thread, because it also waits for a file that is still in iCloud.
            try await Task.detached {
                var problem: NSError?
                var failure: Error?
                NSFileCoordinator().coordinate(readingItemAt: picked, options: [], error: &problem) { url in
                    do { try FileManager.default.copyItem(at: url, to: copy) } catch { failure = error }
                }
                if let problem { throw problem }
                if let failure { throw failure }
            }.value
            let asset = AVURLAsset(url: copy)
            let seconds = try await asset.load(.duration).seconds
            guard seconds.isFinite, seconds > 0, try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw Unreadable() }
            return Source(url: copy, name: picked.deletingPathExtension().lastPathComponent, seconds: seconds)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    static func discard(_ source: Source) {
        try? FileManager.default.removeItem(at: source.url.deletingLastPathComponent())
    }

    /// The chosen part as a small AAC file, next to the copy.
    static func clip(_ source: Source, from start: Double) async throws -> URL {
        let end = source.url.deletingLastPathComponent().appendingPathComponent("clip-\(UUID().uuidString).m4a")
        guard let export = AVAssetExportSession(asset: AVURLAsset(url: source.url), presetName: AVAssetExportPresetAppleM4A) else {
            throw Unreadable()
        }
        export.timeRange = CMTimeRange(start: CMTime(seconds: min(start, source.lastStart), preferredTimescale: 600),
                                       duration: CMTime(seconds: min(longest, source.seconds), preferredTimescale: 600))
        try await export.export(to: end, as: .m4a)
        return end
    }

    /// What the car has: nil without a sound of its own.
    struct OnCar: Decodable, Sendable { let name: String? }
}

extension CarLink {
    func startSound() async throws -> CarStartSound.OnCar {
        try JSONDecoder().decode(CarStartSound.OnCar.self, from: try await send("GET", "/startsound", [:]))
    }

    func sendStartSound(_ clip: URL, name: String) async throws {
        let data = try Data(contentsOf: clip)
        _ = try await send("PUT", "/startsound", ["name": "\(name).m4a"], body: data, timeout: 60)
    }

    func removeStartSound() async throws { _ = try await send("DELETE", "/startsound", [:]) }
}

struct CarStartSoundCard: View {
    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @ObservedObject private var link = CarLink.shared

    @State private var choosing = false
    @State private var source: CarStartSound.Source?
    @State private var start = 0.0
    @State private var busy = false
    @State private var onCar: String?
    @State private var note: String?
    @State private var player: AVAudioPlayer?
    @State private var ending: Task<Void, Never>?

    private var accent: Color { accentManager.current.accent }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Start sound").font(.headline).foregroundStyle(tokens.colors.textPrimary)
                Text(note ?? about).font(.footnote).foregroundStyle(tokens.colors.textSecondary)
            }
            if let source { editor(source) }
            HStack(spacing: 12) {
                Button { choosing = true } label: {
                    Label(source == nil ? "Choose a Sound" : "Choose Another", systemImage: "waveform").frame(maxWidth: .infinity, minHeight: 32)
                }
                if onCar != nil, source == nil {
                    Button("Remove") { remove() }
                }
            }
            .buttonStyle(.bordered)
            .tint(accent)
            .disabled(busy)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .menuCardStyle()
        .task { await refresh() }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.audio]) { result in
            if case .success(let url) = result { open(url) }
        }
        .onDisappear { silence() }
    }

    private var about: String {
        if let onCar { return onCar.isEmpty ? "Your own sound plays when the car starts." : "\(onCar) plays when the car starts." }
        return "Your own MP3 instead of the spoken welcome, 15 seconds at most."
    }

    @ViewBuilder
    private func editor(_ source: CarStartSound.Source) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(source.name).foregroundStyle(tokens.colors.textPrimary).lineLimit(1)
            if source.lastStart > 0.5 {
                Slider(value: $start, in: 0...source.lastStart) { editing in
                    if editing { silence() }
                }
                .tint(accent)
                .accessibilityLabel("Start of the part")
                .accessibilityValue(time(start))
                Text("From \(time(start)) to \(time(start + CarStartSound.longest)), then it fades out.")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(tokens.colors.textSecondary)
            }
            HStack(spacing: 12) {
                Button { player == nil ? listen(source) : silence() } label: {
                    Label(player == nil ? "Listen" : "Stop", systemImage: player == nil ? "play.fill" : "stop.fill")
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.bordered)
                Button { send(source) } label: {
                    Label("Send to Car", systemImage: "car.fill").frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
            }
            .tint(accent)
            .disabled(busy)
        }
    }

    private func time(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded(.down)).formatted(.time(pattern: .minuteSecond))
    }

    // MARK: Choosing and listening

    private func open(_ url: URL) {
        silence()
        busy = true
        Task {
            defer { busy = false }
            do {
                let new = try await CarStartSound.open(url)
                if let source { CarStartSound.discard(source) }
                source = new
                start = 0
                note = nil
            } catch {
                note = "That sound couldn't be read. Try an MP3 or M4A."
            }
        }
    }

    /// Plays exactly what the car would get.
    private func listen(_ source: CarStartSound.Source) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let clip = try await CarStartSound.clip(source, from: start)
                let session = AVAudioSession.sharedInstance()
                if session.category != .playback { try session.setCategory(.playback) }
                try session.setActive(true)
                let new = try AVAudioPlayer(contentsOf: clip)
                new.play()
                player = new
                ending = Task {
                    try? await Task.sleep(for: .seconds(min(new.duration, CarStartSound.longest - CarStartSound.fade)))
                    guard !Task.isCancelled else { return }
                    if new.isPlaying {
                        new.setVolume(0, fadeDuration: CarStartSound.fade)
                        try? await Task.sleep(for: .seconds(CarStartSound.fade))
                    }
                    if !Task.isCancelled { silence() }
                }
            } catch {
                note = "That sound couldn't be played."
            }
        }
    }

    private func silence() {
        ending?.cancel()
        ending = nil
        player?.stop()
        player = nil
    }

    // MARK: The car

    private func refresh() async {
        do {
            onCar = try await link.startSound().name
        } catch let r as CarLink.Refused {
            if r.status == 404 { note = "Update Bluetooth+ on the car to 0.30 first." }
        } catch {
            // A lost link shows with the next request.
        }
    }

    private func send(_ chosen: CarStartSound.Source) {
        silence()
        busy = true
        Task {
            defer { busy = false }
            do {
                let clip = try await CarStartSound.clip(chosen, from: start)
                try await link.sendStartSound(clip, name: chosen.name)
                CarStartSound.discard(chosen)
                source = nil
                onCar = chosen.name
                note = nil
            } catch {
                explain(error)
            }
        }
    }

    private func remove() {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await link.removeStartSound()
                onCar = nil
                note = nil
            } catch {
                explain(error)
            }
        }
    }

    private func explain(_ error: Error) {
        switch error {
        case let r as CarLink.Refused where r.status == 401: link.unpaired()
        case let r as CarLink.Refused where r.status == 404: note = "Update Bluetooth+ on the car to 0.30 first."
        case let r as CarLink.Refused where r.status == 415: note = "The car can't play that sound."
        case is CarLink.Refused: note = "The car couldn't save that sound."
        case is URLError: link.lost(error)
        default: note = "That sound couldn't be cut. Try an MP3 or M4A."
        }
    }
}
