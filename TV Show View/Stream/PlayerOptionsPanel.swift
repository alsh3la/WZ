//
//  PlayerOptionsPanel.swift
//  Grim
//
//  Created by rs on 17/10/2026.
//


//
//  PlayerOptionsPanel.swift
//  One overlay for Sources, Audio and Subtitles. A plain view (not a Menu), so the
//  player's once-a-second updates can't dismiss or reset it; it only re-reads what it shows.
//

import SwiftUI
import UIKit

/// Skip Intro settings, shared by the player overlay and the Intro tab (UserDefaults via @AppStorage).
enum IntroSkip {
    static let enabledKey = "qrmzi.player.introSkip.enabled"
    static let secondsKey = "qrmzi.player.introSkip.seconds"
    static let windowKey = "qrmzi.player.introSkip.window"
    static let dbKey = "qrmzi.player.introSkip.skipdb"
    static let defaultSeconds = 85
    static let defaultWindow = 300
    static let secondsRange = 5...300
    static let windowRange = 30...1800
    static let presets = [30, 60, 85, 90, 120]
}

struct PlayerOptionsPanel: View {
    @Environment(StreamingHub.self) private var hub
    let onClose: () -> Void
    @State private var tab: Tab
    @State private var season: Int?
    @State private var logos: [String: URL] = [:]       // addonID (manifest URL) -> logo
    @State private var penalties: [String: Int] = [:]   // healthKey (add-on + server) -> failure strikes this session
    @State private var sizes: [String: Int64] = [:]     // StreamSource.id -> file size the server reported
    @State private var qualityFilter: QualityFilter = .all
    @State private var addonFilter: String?              // addonID
    @State private var hideFailing = false
    @State private var pluginFilter = false              // show plugin sources only (loaded on demand)
    @State private var hasPlugins = false
    @State private var subtitleQuery = ""
    @State private var dragOffset: CGFloat = 0
    @State private var customURL = ""
    @State private var customURLError: String?
    @AppStorage(IntroSkip.enabledKey) private var introEnabled = true
    @AppStorage(IntroSkip.secondsKey) private var introSeconds = IntroSkip.defaultSeconds
    @AppStorage(IntroSkip.windowKey) private var introWindow = IntroSkip.defaultWindow
    @AppStorage(IntroSkip.dbKey) private var introUseDB = true
    @AppStorage(PlaybackEngine.defaultSubtitleLanguageKey) private var defaultSubLang = "ar"

    private static let subtitleLanguages: [(code: String, name: String)] = [
        ("ar", "Arabic"), ("en", "English"), ("fr", "French"), ("es", "Spanish"), ("de", "German"),
        ("tr", "Turkish"), ("hi", "Hindi"), ("fa", "Persian"), ("ur", "Urdu"), ("pt", "Portuguese"), ("ru", "Russian"),
    ]

    /// Sources whose size is asked from the server at once (the rest wait their turn), and per list.
    private static let sizeProbeParallel = 4
    private static let sizeProbeLimit = 40

    @State private var prefTick = 0   // re-reads the per-title choices after "Forget"
    // Same UserDefaults keys StreamSubtitleOverlay.Style and the local VLC player use.
    @AppStorage("vlcSubFontSize") private var subSize = 0
    @AppStorage("vlcSubFontColor") private var subColor = 0
    @AppStorage("vlcSubBgOpacity") private var subBg = 0
    @AppStorage("vlcSubPositionX") private var subX = 0.5
    @AppStorage("vlcSubPositionY") private var subY = 1.0

    enum Tab { case sources, audio, subtitles, episodes, intro, display }

    enum QualityFilter: String, CaseIterable, Identifiable {
        case all = "All", uhd = "4K", fhd = "1080p", hd = "720p", other = "Other"
        var id: String { rawValue }
        func matches(_ q: Int?) -> Bool {
            switch self {
            case .all: return true
            case .uhd: return (q ?? 0) >= 2160
            case .fhd: return (1080..<2160).contains(q ?? 0)
            case .hd: return (720..<1080).contains(q ?? 0)
            case .other: return q == nil || (q ?? 0) < 720
            }
        }
    }

    init(initialTab: Tab = .sources, onClose: @escaping () -> Void) {
        self.onClose = onClose
        _tab = State(initialValue: initialTab)
    }

    private var engine: PlaybackEngine { hub.engine }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                Color.black.opacity(dimOpacity)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onClose)

                card
                    .frame(maxWidth: 680)
                    .frame(height: min(geo.size.height * 0.92, 760))
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                    .offset(y: dragOffset)
            }
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .task {
            let list = await hub.client.addons()
            logos = Dictionary(
                list.compactMap { a in a.logo.map { (a.manifestURL.absoluteString, $0) } },
                uniquingKeysWith: { first, _ in first }
            )
            hasPlugins = await hub.client.hasEnabledPlugins()
        }
        .onChange(of: engine.episode?.id) { _, _ in resetSourceFilters() }
        .task(id: engine.sources.map(\.id)) {
            var out: [String: Int] = [:]
            for s in engine.sources { out[s.healthKey] = await engine.healthPenalty(s.healthKey) }
            penalties = out
        }
        .task(id: sizeProbeKey) { await probeSizes() }
    }

    // MARK: Card

    private var card: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 10) {
            Capsule()
                .fill(Color.white.opacity(0.25))
                .frame(width: 36, height: 4)
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    AppHeaderTheme.eyebrowText("PLAYBACK")
                    Text("Options")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                }
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(BS.secondary)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(BS.cardFill))
                        .overlay(Circle().stroke(BS.cardStroke, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            }
            .contentShape(Rectangle())
            .gesture(dismissDrag)   // pull the header down to close

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if engine.episodes.count > 1 {
                        ChipButton(title: chipTitle("Episodes", engine.episodes.count), isSelected: tab == .episodes) { tab = .episodes }
                    }
                    ChipButton(title: chipTitle("Sources", engine.sources.count), isSelected: tab == .sources) { tab = .sources }
                    ChipButton(title: chipTitle("Audio", engine.audioTracks.count), isSelected: tab == .audio) { tab = .audio }
                    ChipButton(title: chipTitle("Subtitles", engine.subtitleTracks.count + engine.embeddedSubtitles.count), isSelected: tab == .subtitles) { tab = .subtitles }
                    ChipButton(title: "Display", isSelected: tab == .display) { tab = .display }
                    ChipButton(title: "Intro", isSelected: tab == .intro) { tab = .intro }
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch tab {
                    case .sources: sourcesTab
                    case .audio: audioTab
                    case .subtitles: subtitlesTab
                    case .episodes: episodesTab
                    case .intro: introTab
                    case .display: displayTab
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.black.opacity(0.7)))
        )
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
    }

    /// Backdrop fades as the card is pulled down.
    private var dimOpacity: Double {
        let progress: CGFloat = min(dragOffset / 300, 1)
        return 0.45 * Double(1 - progress)
    }

    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { v in dragOffset = max(v.translation.height, 0) }
            .onEnded { v in
                if v.translation.height > 90 || v.predictedEndTranslation.height > 260 {
                    onClose()
                } else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { dragOffset = 0 }
                }
            }
    }

    private func chipTitle(_ name: String, _ count: Int) -> String {
        count > 0 ? "\(name) · \(count)" : name
    }

    // MARK: Tabs

    @ViewBuilder private var episodesTab: some View {
        let all = engine.episodes.filter { !$0.isFiller }   // added (filler) episodes aren't listed in the player
        let seasons = Array(Set(all.map(\.season))).sorted { ($0 == 0 ? Int.max : $0) < ($1 == 0 ? Int.max : $1) }
        let current = season ?? engine.episode?.season ?? seasons.first ?? 1
        if seasons.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(seasons, id: \.self) { s in
                        ChipButton(title: s == 0 ? "Specials" : "Season \(s)", isSelected: s == current) { season = s }
                    }
                }
            }
        }
        BSCard {
            let list = all.filter { $0.season == current }
            ForEach(Array(list.enumerated()), id: \.element.id) { index, ep in
                if index > 0 { BSDivider() }
                EpisodeRow(episode: ep, showTitle: hub.playingTitle, addonID: engine.progressScope) {
                    if ep.id != engine.episode?.id { engine.play(ep) }
                    onClose()
                }
                .overlay(alignment: .topTrailing) {
                    if ep.id == engine.episode?.id {
                        Text("PLAYING")
                            .font(.system(size: 9, weight: .heavy))
                            .tracking(1)
                            .foregroundColor(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(BS.link))
                            .padding(8)
                    }
                }
            }
        }
    }

    @ViewBuilder private var sourcesTab: some View {
        loadURLCard
        reconnectButton
        if engine.sources.isEmpty && !hasPlugins {
            note(engine.state == .resolving ? "Finding streams…" : "No sources for this title.")
        } else {
            sourceFilters
            let list = visibleSources
            if pluginFilter && engine.pluginsLoading && list.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().tint(.white)
                    Text("Loading plugin sources…")
                        .font(.system(size: 13)).foregroundColor(BS.tertiary)
                }
                .padding(.horizontal, 4)
            } else if list.isEmpty {
                note(emptySourcesText)
                Button { resetSourceFilters() } label: {
                    Text("Clear filters")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(BS.link)
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.plain)
            } else {
                if list.count != baseSources.count {
                    note("\(list.count) of \(baseSources.count) sources")
                }
                BSCard {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, s in
                        if index > 0 { BSDivider() }
                        sourceRow(s)
                    }
                }
            }
            if engine.sourcesLoading {
                HStack(spacing: 8) {
                    ProgressView().tint(.white)
                    Text("Searching more add-ons…")
                        .font(.system(size: 13)).foregroundColor(BS.tertiary)
                }
                .padding(.horizontal, 4)
            }
            if engine.preferredSourceKey != nil {
                note("Pinned server is tried first on every title. Pick another to change it.")
                Button { UIImpactFeedbackGenerator(style: .light).impactOccurred(); engine.clearPreferredSource() } label: {
                    Text("Forget preferred source")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(BS.link)
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Load from URL

    /// Plays any direct video link (mp4 / mkv / m3u8) in place of the current stream, from the current position.
    private var loadURLCard: some View {
        let empty = customURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            caption("Load from URL")
            HStack(spacing: 8) {
                Image(systemName: "link").foregroundColor(BS.tertiary)
                TextField("", text: $customURL, prompt: Text("https://…/video.mp4 or .m3u8").foregroundColor(BS.tertiary))
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundColor(.white)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .onSubmit(loadCustomURL)
                    .onChange(of: customURL) { _, _ in customURLError = nil }
                if empty {
                    Button {
                        if let clip = UIPasteboard.general.string { customURL = clip }
                    } label: {
                        Image(systemName: "doc.on.clipboard").foregroundColor(BS.link)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Paste from clipboard")
                } else {
                    Button { customURL = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(BS.tertiary)
                    }
                    .buttonStyle(.plain)
                }
                Button(action: loadCustomURL) {
                    Text("Play")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(empty ? Color.white.opacity(0.35) : Color.white))
                }
                .buttonStyle(.plain)
                .disabled(empty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(BS.cardFill)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
            if let customURLError {
                Text(customURLError).font(.system(size: 12)).foregroundColor(BS.red).padding(.horizontal, 4)
            } else {
                note("Replaces the current stream and keeps your position. Subtitles stay as they are.")
            }
        }
    }

    private func loadCustomURL() {
        var text = customURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if !text.contains("://") { text = "https://" + text }
        let url = URL(string: text)
            ?? text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap { URL(string: $0) }
        guard let url, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil else {
            customURLError = "That isn't a valid http(s) link."
            return
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        customURLError = nil
        customURL = ""
        engine.playCustomURL(url)
        onClose()
    }

    // MARK: Reconnect

    /// Restarts the stream that is playing now (same server, same position). Does not change the pinned server.
    @ViewBuilder private var reconnectButton: some View {
        if engine.episode != nil {   // also after a failed start, when there is no source yet
            BSCard {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    engine.reconnect()
                    onClose()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(BS.link)
                            .frame(width: 34, height: 34)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Reconnect to the Same Source")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            Text("Refresh · resumes from where you are")
                                .font(.system(size: 12))
                                .foregroundColor(BS.tertiary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(BSRowButtonStyle())
            }
        }
    }

    // MARK: Source filters

    /// Plugin sources are independent of the normal list: the Plugins chip swaps one for the other.
    private var baseSources: [StreamSource] { pluginFilter ? engine.pluginSources : engine.sources }

    private var emptySourcesText: String {
        if pluginFilter { return "No plugin sources for this title. Plugins need a TMDB key and a title with an IMDb or TMDB id." }
        return engine.sources.isEmpty ? "No sources for this title." : "No sources match these filters."
    }

    /// A chip whose add-on no longer has sources must not keep hiding the rest.
    private var activeAddonFilter: String? {
        addonFilter.flatMap { id in baseSources.contains { $0.addonID == id } ? id : nil }
    }

    private var visibleSources: [StreamSource] {
        baseSources.filter { s in
            qualityFilter.matches(s.quality)
                && (activeAddonFilter == nil || s.addonID == activeAddonFilter)
                && !(hideFailing && (penalties[s.healthKey] ?? 0) >= 2)
        }
    }

    private var addonOptions: [(id: String, name: String)] {
        var seen = Set<String>()
        return baseSources.compactMap { s in
            seen.insert(s.addonID).inserted ? (s.addonID, s.addonName) : nil
        }
    }

    private func resetSourceFilters() {
        qualityFilter = .all
        addonFilter = nil
        hideFailing = false
        pluginFilter = false
    }

    private func pick(_ change: () -> Void) {
        UISelectionFeedbackGenerator().selectionChanged()
        change()
    }

    @ViewBuilder private var sourceFilters: some View {
        let all = baseSources
        let qualities = QualityFilter.allCases.filter { f in f == .all || all.contains { f.matches($0.quality) } }
        let addons = addonOptions
        let hasFailing = all.contains { (penalties[$0.healthKey] ?? 0) >= 2 }
        if qualities.count > 2 || addons.count > 1 || hasFailing || hasPlugins {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if hasPlugins {
                        ChipButton(
                            title: engine.pluginsLoaded ? chipTitle("Plugins", engine.pluginSources.count) : "Plugins",
                            isSelected: pluginFilter
                        ) {
                            pick {
                                pluginFilter.toggle()
                                if pluginFilter { engine.loadPluginSources() }
                            }
                        }
                    }
                    if qualities.count > 2 {
                        ForEach(qualities) { f in
                            ChipButton(title: f.rawValue, isSelected: qualityFilter == f) { pick { qualityFilter = f } }
                        }
                    }
                    if addons.count > 1 {
                        ForEach(addons, id: \.id) { a in
                            ChipButton(title: a.name, isSelected: activeAddonFilter == a.id) {
                                pick { addonFilter = addonFilter == a.id ? nil : a.id }
                            }
                        }
                    }
                    if hasFailing {
                        ChipButton(title: "Hide failing", isSelected: hideFailing) { pick { hideFailing.toggle() } }
                    }
                }
            }
        }
    }

    // MARK: Media size

    /// Changes when the Sources tab shows a different list (filters, Plugins chip, new sources): re-probes it.
    private var sizeProbeKey: [String] {
        guard tab == .sources else { return [] }
        return visibleSources.prefix(Self.sizeProbeLimit).map(\.id)
    }

    /// Size shown on a row: the stream's own text / the file on disk first, else what the server reported.
    private func mediaSize(_ s: StreamSource) -> Int64? {
        MediaSize.known(s) ?? sizes[s.id]
    }

    /// Asks the servers of the visible direct sources that don't state a size (4 at a time, each link once per session).
    private func probeSizes() async {
        let targets = visibleSources.prefix(Self.sizeProbeLimit).filter {
            sizes[$0.id] == nil && MediaSize.known($0) == nil && MediaSize.canProbe($0)
        }
        guard !targets.isEmpty else { return }
        await withTaskGroup(of: (String, Int64?).self) { group in
            var next = 0
            func addNext() {
                guard next < targets.count else { return }
                let s = targets[next]
                next += 1
                group.addTask { (s.id, await MediaSizeProbe.shared.size(of: s)) }
            }
            for _ in 0..<Self.sizeProbeParallel { addNext() }
            for await (id, size) in group {
                if Task.isCancelled { group.cancelAll(); return }
                if let size { sizes[id] = size }
                addNext()
            }
        }
    }

    @ViewBuilder private var audioTab: some View {
        if let server = engine.source?.server { caption(server) }
        if engine.audioTracks.isEmpty {
            note("No audio track info for this stream.")
        } else {
            BSCard {
                ForEach(Array(engine.audioTracks.enumerated()), id: \.element.id) { index, track in
                    if index > 0 { BSDivider() }
                    row(title: track.title, detail: nil, selected: track.id == engine.selectedAudioID) {
                        engine.selectAudio(track)
                    }
                }
            }
            if engine.audioTracks.count < 2 { note("No other audio tracks in this stream.") }
        }
        if let listed = engine.source?.audio { note("Source lists: \(listed)") }
        forgetPrefsButton
    }

    @ViewBuilder private var subtitlesTab: some View {
        if engine.subtitleTracks.count > 5 { subtitleSearch }
        BSCard {
            row(title: "Off", detail: nil, selected: engine.selectedSubtitle == nil && engine.selectedEmbeddedID == nil) { engine.selectSubtitle(nil) }
            ForEach(engine.embeddedSubtitles) { track in
                BSDivider()
                row(title: track.title, detail: "Embedded in the stream", selected: track.id == engine.selectedEmbeddedID) {
                    engine.selectEmbeddedSubtitle(track)
                }
            }
            ForEach(filteredSubtitleIndices, id: \.self) { index in
                let track = engine.subtitleTracks[index]
                BSDivider()
                row(title: trackName(at: index), detail: track.url.host, selected: track.id == engine.selectedSubtitle?.id) {
                    engine.selectSubtitle(track)
                }
            }
        }
        if !subtitleQuery.isEmpty, filteredSubtitleIndices.isEmpty {
            note("No subtitles match “\(subtitleQuery)”.")
        }
        if engine.selectedSubtitle != nil {
            BSCard { syncControls }
        }
        BSCard { defaultLanguageRow }
        forgetPrefsButton
        if engine.subtitlesLoading {
            HStack(spacing: 8) {
                ProgressView().tint(.white)
                Text(engine.subtitleTracks.isEmpty ? "Searching for subtitles…" : "Still searching…")
                    .font(.system(size: 13)).foregroundColor(BS.tertiary)
            }
            .padding(.horizontal, 4)
        } else if engine.subtitleTracks.isEmpty && engine.embeddedSubtitles.isEmpty {
            note("No subtitles available. Install a subtitle add-on in Add-ons.")
        }
    }

    /// Language auto-selected when a title has subtitles in it (until a track is picked by hand).
    private var defaultLanguageRow: some View {
        let name = Self.subtitleLanguages.first { $0.code == defaultSubLang }?.name ?? defaultSubLang.uppercased()
        return Menu {
            ForEach(Self.subtitleLanguages, id: \.code) { lang in
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    engine.setDefaultSubtitleLanguage(lang.code)
                } label: {
                    if lang.code == defaultSubLang { Label(lang.name, systemImage: "checkmark") } else { Text(lang.name) }
                }
            }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Default language")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                    Text("Picked automatically when available.")
                        .font(.system(size: 12))
                        .foregroundColor(BS.tertiary)
                }
                Spacer(minLength: 8)
                Text(name).font(.system(size: 14, weight: .semibold)).foregroundColor(BS.link)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 12, weight: .semibold)).foregroundColor(BS.tertiary)
            }
            .padding(12)
            .contentShape(Rectangle())
        }
    }

    // MARK: Display tab (aspect ratio + subtitle style)

    private static let sizeSteps: [(label: String, pct: Int)] = [("Small", 75), ("Normal", 100), ("Large", 150), ("Huge", 200)]
    // Same options and values as the local file player's subtitle settings (VLCPlayerViewController).
    /// `bgOpacity` is 0...255 (SubtitleOverlayView).
    private static let backgroundSteps: [(label: String, value: Int)] = [("None", 0), ("Semi", 128), ("Black", 230)]
    private static let colorSteps: [Int] = [0xFFFFFF, 0xFFFF00, 0x00FF80, 0x00FFFF]
    private static let styleKeys = ["vlcSubFontSize", "vlcSubFontColor", "vlcSubBgOpacity", "vlcSubPositionX", "vlcSubPositionY"]

    @ViewBuilder private var displayTab: some View {
        caption("Aspect ratio")
        HStack(spacing: 8) {
            ForEach(VideoAspect.allCases) { mode in
                ChipButton(title: mode.title, isSelected: engine.aspect == mode) { pick { engine.setAspect(mode) } }
            }
            Spacer(minLength: 0)
        }
        note("Fill crops the picture to the screen. 16:9 and 4:3 stretch it. Also on the button in the top bar.")

        caption("Subtitle style")
        subtitlePreview
        BSCard {
            VStack(alignment: .leading, spacing: 0) {
                styleBlock("Size") {
                    HStack(spacing: 8) {
                        ForEach(Self.sizeSteps, id: \.pct) { step in
                            ChipButton(title: step.label, isSelected: (subSize == 0 ? 100 : subSize) == step.pct) { pick { subSize = step.pct } }
                        }
                    }
                }
                BSDivider()
                styleBlock("Colour") {
                    HStack(spacing: 14) {
                        ForEach(Self.colorSteps, id: \.self) { hex in
                            let on = (subColor == 0 ? 0xFFFFFF : subColor) == hex
                            Button { pick { subColor = hex } } label: {
                                Circle().fill(Color(hex: UInt32(hex)))
                                    .frame(width: 28, height: 28)
                                    .overlay(Circle().stroke(on ? BS.link : Color.white.opacity(0.25), lineWidth: on ? 3 : 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                BSDivider()
                styleBlock("Background") {
                    HStack(spacing: 8) {
                        ForEach(Self.backgroundSteps, id: \.value) { step in
                            ChipButton(title: step.label, isSelected: subBg == step.value) { pick { subBg = step.value } }
                        }
                    }
                }
                BSDivider()
                styleBlock("Vertical position") {
                    HStack(spacing: 10) {
                        Text("Top").font(.system(size: 11)).foregroundColor(BS.tertiary)
                        Slider(value: $subY, in: 0...1).tint(BS.link)
                        Text("Bottom").font(.system(size: 11)).foregroundColor(BS.tertiary)
                    }
                }
                BSDivider()
                styleBlock("Horizontal position") {
                    HStack(spacing: 10) {
                        Text("Left").font(.system(size: 11)).foregroundColor(BS.tertiary)
                        Slider(value: $subX, in: 0...1).tint(BS.link)
                        Text("Right").font(.system(size: 11)).foregroundColor(BS.tertiary)
                    }
                }
            }
        }
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            for k in Self.styleKeys { UserDefaults.standard.removeObject(forKey: k) }
        } label: {
            Text("Reset subtitle style")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(BS.link)
                .padding(.horizontal, 4)
        }
        .buttonStyle(.plain)
    }

    private func styleBlock<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundColor(.white)
            ScrollView(.horizontal, showsIndicators: false) { content().padding(.vertical, 2) }
        }
        .padding(12)
    }

    /// The real subtitle overlay laid out at full screen size, then scaled down, so size and position match the player.
    private var subtitlePreview: some View {
        let b = UIScreen.main.bounds.size
        let ref = CGSize(width: max(b.width, b.height), height: min(b.width, b.height))
        return GeometryReader { geo in
            let scale = geo.size.width / ref.width
            ZStack {
                previewBackdrop
                StreamSubtitleOverlay(text: "This is a subtitle preview\nهذه معاينة للترجمة", bottomInset: 28)
            }
            .frame(width: ref.width, height: ref.height)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: geo.size.width, height: ref.height * scale, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .aspectRatio(ref.width / ref.height, contentMode: .fit)
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
    }

    @ViewBuilder private var previewBackdrop: some View {
        if let url = hub.playingBackdrop {
            PosterImage(url: url, title: "")
        } else {
            LinearGradient(colors: [Color(white: 0.2), Color(white: 0.05)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    /// Clears this title's own audio / subtitle choices so it follows the global last pick again.
    @ViewBuilder private var forgetPrefsButton: some View {
        let _ = prefTick
        if let id = engine.episode?.mediaID, TrackPreferenceStore.shared.has(id) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                TrackPreferenceStore.shared.clear(id)
                prefTick += 1
            } label: {
                Text("Forget audio & subtitle choices for this title")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(BS.link)
                    .padding(.horizontal, 4)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: Intro tab

    @ViewBuilder private var introTab: some View {
        BSCard {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Skip Intro button")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                        Text("Shows over the video at the start of each episode.")
                            .font(.system(size: 12))
                            .foregroundColor(BS.tertiary)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: $introEnabled).labelsHidden().tint(BS.toggleTint)
                }
                .padding(12)

                BSDivider()
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Use online timestamps")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                        Text(skipDBStatus)
                            .font(.system(size: 12))
                            .foregroundColor(BS.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: $introUseDB).labelsHidden().tint(BS.toggleTint)
                }
                .padding(12)

                BSDivider()
                caption("Manual skip (when there are no timestamps)")
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                introStepper(
                    title: "Skip length",
                    value: "\(introSeconds)s",
                    minus: { introSeconds = max(introSeconds - 5, IntroSkip.secondsRange.lowerBound) },
                    plus: { introSeconds = min(introSeconds + 5, IntroSkip.secondsRange.upperBound) }
                )
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(IntroSkip.presets, id: \.self) { sec in
                            ChipButton(title: "\(sec)s", isSelected: introSeconds == sec) {
                                pick { introSeconds = sec }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .padding(.bottom, 12)

                BSDivider()
                introStepper(
                    title: "Show during the first",
                    value: PlayerControlsBar.format(Double(introWindow)),
                    minus: { introWindow = max(introWindow - 30, IntroSkip.windowRange.lowerBound) },
                    plus: { introWindow = min(introWindow + 30, IntroSkip.windowRange.upperBound) }
                )
            }
            .opacity(introEnabled ? 1 : 0.5)
        }
        note("With online timestamps, the button appears exactly during the intro and jumps to its end. Without it, the button appears during the window above and jumps forward by the skip length. The same lookup also marks recap, credits and preview on the scrubber and raises the Up Next card over the credits. Series episodes only, once per episode.")
        if introSeconds != IntroSkip.defaultSeconds || introWindow != IntroSkip.defaultWindow {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                introSeconds = IntroSkip.defaultSeconds
                introWindow = IntroSkip.defaultWindow
            } label: {
                Text("Reset to defaults")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(BS.link)
                    .padding(.horizontal, 4)
            }
            .buttonStyle(.plain)
        }
    }

    /// What the online lookup (SkipDB, IntroDB, TheIntroDB) found for the episode that is playing.
    private var skipDBStatus: String {
        guard introUseDB else { return "Off. Manual skip only." }
        let marks = engine.skipMarks
        if let seg = marks.intro {
            var text = "\(seg.source): \(PlayerControlsBar.format(seg.start)) – \(PlayerControlsBar.format(seg.end)) (\(seg.match))"
            let extras = SegmentKind.allCases.filter { $0 != .intro && marks[$0] != nil }.map(\.rawValue)
            if !extras.isEmpty { text += " · TheIntroDB: " + extras.joined(separator: ", ") }
            return text
        }
        if engine.skipLookupDone { return "None for this episode. Using manual skip." }
        return "SkipDB, IntroDB, then TheIntroDB, looked up by IMDb id."
    }

    private func introStepper(title: String, value: String,
                              minus: @escaping () -> Void, plus: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(1)
            Spacer(minLength: 8)
            syncButton("−", action: minus)
            Text(value)
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundColor(BS.link)
                .frame(minWidth: 58)
            syncButton("+", action: plus)
        }
        .padding(12)
        .disabled(!introEnabled)
    }

    // MARK: Pieces

    private func row(title: String, detail: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 12))
                            .foregroundColor(BS.tertiary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundColor(BS.link)
                }
            }
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(BSRowButtonStyle())
    }

    // MARK: Source row (logo, health dot, quality + size pills)

    private func sourceRow(_ s: StreamSource) -> some View {
        let selected = s.id == engine.source?.id
        let penalty = penalties[s.healthKey] ?? 0
        let detail = sourceDetail(s)
        let size = mediaSize(s)
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            engine.switchSource(s)
            onClose()
        } label: {
            HStack(spacing: 12) {
                PosterImage(url: logos[s.addonID], title: s.addonName)
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        Circle()
                            .fill(healthColor(penalty))
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(Color.black, lineWidth: 2))
                            .offset(x: 3, y: 3)
                    }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(s.server)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        if let q = s.quality { qualityPill(q) }
                        if let size { sizePill(size) }
                        if s.healthKey == engine.preferredSourceKey {
                            Image(systemName: "pin.fill").font(.system(size: 10)).foregroundColor(BS.link)
                        }
                    }
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 12))
                            .foregroundColor(BS.tertiary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundColor(BS.link)
                }
            }
            .padding(12)
            .opacity(penalty >= 2 && !selected ? 0.55 : 1)   // repeatedly failing: dimmed
            .contentShape(Rectangle())
        }
        .buttonStyle(BSRowButtonStyle())
        .animation(.easeOut(duration: 0.2), value: size)
    }

    private func qualityPill(_ q: Int) -> some View {
        let high = q >= 1080
        return Text(q >= 2160 ? "4K" : "\(q)p")
            .font(.system(size: 10, weight: .heavy, design: .rounded))
            .tracking(0.5)
            .foregroundColor(high ? .black : BS.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(high ? AnyShapeStyle(BS.link) : AnyShapeStyle(Color.white.opacity(0.12))))
            .fixedSize()
    }

    /// "1.4 GB" next to the quality pill. Never squeezed: the server name truncates first.
    private func sizePill(_ bytes: Int64) -> some View {
        Text(MediaSize.format(bytes))
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundColor(BS.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
            .lineLimit(1)
            .fixedSize()
            .transition(.opacity)
            .accessibilityLabel("Size \(MediaSize.format(bytes))")
    }

    private func healthColor(_ penalty: Int) -> Color {
        switch penalty {
        case 0: return .green
        case 1: return .orange
        default: return .red
        }
    }

    // MARK: Subtitle search

    /// Indexes into `engine.subtitleTracks` (kept as indexes so duplicate-language numbering stays stable).
    private var filteredSubtitleIndices: [Int] {
        let tracks = engine.subtitleTracks
        let q = subtitleQuery.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return Array(tracks.indices) }
        return tracks.indices.filter { i in
            trackName(at: i).lowercased().contains(q)
                || tracks[i].language.lowercased().contains(q)
                || (tracks[i].url.host ?? "").lowercased().contains(q)
        }
    }

    private var subtitleSearch: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(BS.tertiary)
            TextField("", text: $subtitleQuery, prompt: Text("Search language or source").foregroundColor(BS.tertiary))
                .font(.system(size: 14))
                .foregroundColor(.white)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !subtitleQuery.isEmpty {
                Button { subtitleQuery = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(BS.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(BS.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
    }

    // MARK: Subtitle sync

    private var syncControls: some View {
        HStack(spacing: 8) {
            Text("SYNC")
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.2)
                .foregroundColor(BS.tertiary)
            Spacer(minLength: 0)
            syncButton("−0.5s") { engine.adjustSubtitleDelay(by: -0.5) }
            Text(String(format: "%+.1fs", engine.subtitleDelay))
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundColor(engine.subtitleDelay == 0 ? BS.secondary : BS.link)
                .frame(minWidth: 54)
            syncButton("+0.5s") { engine.adjustSubtitleDelay(by: 0.5) }
            if engine.subtitleDelay != 0 {
                syncButton("Reset") { engine.resetSubtitleDelay() }
            }
        }
        .padding(12)
    }

    private func syncButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundColor(BS.tertiary)
            .padding(.horizontal, 4)
    }

    private func caption(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.2)
            .foregroundColor(BS.tertiary)
            .padding(.horizontal, 4)
    }

    private func sourceDetail(_ s: StreamSource) -> String {
        var bits: [String] = []
        switch s.kind {
        case .direct: break
        case .hls: bits.append("HLS")
        case .relayed: bits.append("Relay")
        }
        if let a = s.audio { bits.append(a) }
        if s.isPlugin, let first = s.detail?.split(whereSeparator: \.isNewline).first { bits.append(String(first)) }
        return bits.joined(separator: " · ")
    }

    private func trackName(at index: Int) -> String {
        let tracks = engine.subtitleTracks
        let name = tracks[index].displayLanguage
        guard tracks.filter({ $0.displayLanguage == name }).count > 1 else { return name }
        return "\(name) \(tracks[...index].filter { $0.displayLanguage == name }.count)"
    }
}
