//
//  CarRemote.swift
//  Menu tab: Car > Remote Control.
//
//  Shows what plays on the car's screen and steers it: play, skip, shuffle, the timeline, and the songs on its USB.
//  Desk.java in Bluetooth+ is the other side. A press that got lost on the way is sent again with the same number,
//  so the car counts it once. When the car stops answering, this page looks for it until it is back.
//

import SwiftUI

// MARK: - Model

@MainActor
final class CarRemote: ObservableObject {
    static let shared = CarRemote()

    struct Playing: Equatable {
        var title: String?
        var artist = ""
        var isPlaying = false
        /// Seconds, or nil when the car doesn't know it.
        var at: Double?
        var length = 0.0
        /// From the car's USB, not from a phone over Bluetooth.
        var isFile = false
        var canSeek = false
        var shuffles = false
        /// The car knows a press by its number, so it can be sent twice.
        var countsOnce = false
        var heard = Date()

        func position(at now: Date) -> Double {
            let p = (at ?? 0) + (isPlaying ? now.timeIntervalSince(heard) : 0)
            return min(max(p, 0), max(length, 0))
        }
    }

    enum Reach { case looking, connected, tooOld }

    @Published private(set) var playing: Playing?
    @Published private(set) var cover: UIImage?
    @Published private(set) var reach: Reach = .looking
    @Published private(set) var note: String?

    private let link = CarLink.shared
    private var coverOf: String?
    private var misses = 0
    private var lastPress: Task<Void, Never>?
    private var waitingPresses = 0

    private init() {}

    /// Runs while the page shows.
    func follow() async {
        reach = playing == nil ? .looking : reach
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func refresh() async {
        do {
            let data = try await link.send("GET", "/state", [:], timeout: 5)
            guard let s = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw URLError(.cannotParseResponse) }
            misses = 0
            reach = .connected
            // What was just pressed here already shows, and the car's answer may be older than that.
            guard waitingPresses == 0 else { return }
            var p = Playing()
            p.title = s["title"] as? String
            p.artist = s["artist"] as? String ?? ""
            p.isPlaying = s["playing"] as? Bool ?? false
            let at = (s["at"] as? NSNumber)?.doubleValue ?? -1
            p.at = at < 0 ? nil : at / 1000
            p.length = ((s["length"] as? NSNumber)?.doubleValue ?? 0) / 1000
            p.isFile = s["file"] as? Bool ?? false
            p.canSeek = s["seek"] as? Bool ?? false
            p.shuffles = s["shuffle"] as? Bool ?? false
            p.countsOnce = s["once"] as? Bool ?? false
            playing = p
            await refreshCover(p)
        } catch let r as CarLink.Refused {
            if r.status == 401 { return link.unpaired() }
            // The car's player was busy for a moment, or this is an older Bluetooth+.
            if r.status == 404 { reach = .tooOld }
        } catch {
            guard !Task.isCancelled else { return }
            misses += 1
            // One lost answer is nothing. After two, the car may have a new address.
            guard misses >= 2 else { return }
            reach = .looking
            _ = await link.connect()
        }
    }

    private func refreshCover(_ p: Playing) async {
        let key = p.title.map { $0 + "\n" + p.artist }
        guard key != coverOf else { return }
        coverOf = key
        cover = nil
        guard key != nil else { return }
        let data = try? await link.send("GET", "/art", [:], timeout: 10)
        guard coverOf == key else { return }
        cover = data.flatMap(UIImage.init(data:))
    }

    // MARK: Buttons

    enum Button: String { case toggle, next, previous, shuffle, seek }

    func press(_ button: Button, to seconds: Double = 0) {
        // Shows at once. The next answer of the car corrects it.
        if var p = playing {
            switch button {
            case .toggle:
                p.at = p.at == nil ? nil : p.position(at: Date())
                p.isPlaying.toggle()
            case .shuffle: p.shuffles.toggle()
            case .seek: p.at = seconds
            case .next, .previous: break
            }
            p.heard = Date()
            playing = p
        }
        var query = ["do": button.rawValue, "n": UUID().uuidString]
        if button == .seek { query["ms"] = String(Int(seconds * 1000)) }
        send("/press", query, again: playing?.countsOnce == true)
    }

    /// Choosing the same song twice does no harm, so this may always be sent again.
    func play(_ song: CarSong) { send("/pick", ["at": song.place], again: true) }

    /// In the order of the presses.
    private func send(_ path: String, _ query: [String: String], again: Bool) {
        note = nil
        waitingPresses += 1
        let before = lastPress
        lastPress = Task {
            await before?.value
            await deliver(path, query, again: again)
            waitingPresses -= 1
        }
    }

    private func deliver(_ path: String, _ query: [String: String], again: Bool) async {
        let pressed = Date()
        var tries = 0
        // Later than this, nobody expects it anymore.
        while pressed.timeIntervalSinceNow > -10 {
            do {
                _ = try await link.send("POST", path, query, timeout: 4)
                return
            } catch let r as CarLink.Refused {
                if r.status == 401 { return link.unpaired() }
                if r.status == 404 { note = path == "/pick" ? "That song isn't on the car anymore." : "Update Bluetooth+ on the car for this." }
                return
            } catch {
                tries += 1
                guard again else { break }
                if tries == 2 { _ = await link.connect() }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
        note = "The car didn't get that. Try again."
    }
}

// MARK: - Screen

struct CarRemoteView: View {
    var bottomInset: CGFloat = 0

    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @ObservedObject private var remote = CarRemote.shared
    @ObservedObject private var store = CarPlaylistStore.shared

    @State private var dragged: Double?
    @State private var search = ""

    private static let mostRows = 200

    private var accent: Color { accentManager.current.accent }
    private var isThere: Bool { remote.reach == .connected }

    private var songs: [CarSong] {
        let words = search.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return store.songs }
        return store.songs.filter { ($0.title + " " + $0.artist).localizedStandardContains(words) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                player
                if let note = remote.note {
                    Text(note).font(.subheadline).foregroundStyle(tokens.colors.textSecondary).padding(.horizontal, 4)
                }
                if !store.songs.isEmpty { songList }
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: bottomInset) }
        .menuScreenBackground(image: nil)
        .navigationTitle("Remote Control")
        .navigationBarTitleDisplayMode(.inline)
        .task { await remote.follow() }
    }

    private var stateText: String {
        switch remote.reach {
        case .looking: return "Looking for the car…"
        case .tooOld: return "Update Bluetooth+ on the car to 0.37 or newer."
        case .connected:
            guard let p = remote.playing, p.title != nil else { return "Connected" }
            return p.isFile ? "From the car's USB" : "Over Bluetooth"
        }
    }

    private var player: some View {
        VStack(spacing: 16) {
            HStack(spacing: 8) {
                if remote.reach == .looking { ProgressView().controlSize(.small) }
                Text(stateText).font(.footnote).foregroundStyle(tokens.colors.textSecondary)
            }
            artwork
            VStack(spacing: 4) {
                Text(remote.playing?.title ?? "Nothing is playing")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(tokens.colors.textPrimary)
                Text(remote.playing?.artist ?? " ").foregroundStyle(tokens.colors.textSecondary)
            }
            .lineLimit(2)
            .multilineTextAlignment(.center)
            timeline
            buttons
        }
        .frame(maxWidth: .infinity)
        .menuCardStyle()
    }

    private var artwork: some View {
        Group {
            if let cover = remote.cover {
                Image(uiImage: cover).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 54))
                    .foregroundStyle(accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(accent.opacity(0.12))
            }
        }
        .frame(width: 220, height: 220)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var timeline: some View {
        if let p = remote.playing, p.title != nil, p.at != nil, p.length > 1 {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let now = dragged ?? p.position(at: context.date)
                VStack(spacing: 4) {
                    Slider(value: Binding(get: { now }, set: { dragged = $0 }), in: 0...p.length) { editing in
                        if !editing, let to = dragged {
                            remote.press(.seek, to: to)
                            dragged = nil
                        }
                    }
                    .tint(accent)
                    .disabled(!p.canSeek || !isThere)
                    .accessibilityLabel("Place in the song")
                    .accessibilityValue(Self.time(now))
                    HStack {
                        Text(Self.time(now))
                        Spacer()
                        Text(Self.time(p.length))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(tokens.colors.textSecondary)
                    .accessibilityHidden(true)
                }
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 28) {
            // Keeps the big button in the middle.
            key("shuffle", remote.playing?.shuffles == true ? "Shuffle on" : "Shuffle off", .shuffle, size: 20,
                tint: remote.playing?.shuffles == true ? accent : tokens.colors.textSecondary)
                .opacity(remote.playing?.isFile == true ? 1 : 0)
                .disabled(remote.playing?.isFile != true)
                .accessibilityHidden(remote.playing?.isFile != true)
            key("backward.fill", "Previous", .previous, size: 26, tint: tokens.colors.textPrimary)
            key(remote.playing?.isPlaying == true ? "pause.circle.fill" : "play.circle.fill",
                remote.playing?.isPlaying == true ? "Pause" : "Play", .toggle, size: 64, tint: accent)
            key("forward.fill", "Next", .next, size: 26, tint: tokens.colors.textPrimary)
            Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
        }
        .disabled(!isThere)
        .opacity(isThere ? 1 : 0.4)
    }

    private func key(_ sign: String, _ name: String, _ button: CarRemote.Button, size: CGFloat, tint: Color) -> some View {
        Button { remote.press(button) } label: {
            Image(systemName: sign)
                .font(.system(size: size))
                .foregroundStyle(tint)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }

    private var songList: some View {
        let all = songs
        return VStack(alignment: .leading, spacing: 12) {
            Text("Songs on the car's USB").font(.headline).foregroundStyle(tokens.colors.textPrimary)
            TextField("Title or artist", text: $search)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(all.prefix(Self.mostRows)) { song in
                    Button { remote.play(song) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(song.title).foregroundStyle(tokens.colors.textPrimary)
                            if !song.artist.isEmpty {
                                Text(song.artist).font(.footnote).foregroundStyle(tokens.colors.textSecondary)
                            }
                        }
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .disabled(!isThere)
            .opacity(isThere ? 1 : 0.5)
            if all.isEmpty {
                Text("No song has these words.").font(.footnote).foregroundStyle(tokens.colors.textSecondary)
            } else if all.count > Self.mostRows {
                Text("Search to see the other \(all.count - Self.mostRows).").font(.footnote).foregroundStyle(tokens.colors.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .menuCardStyle()
    }

    private static func time(_ seconds: Double) -> String {
        let s = Int(max(0, seconds))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
