//
//  CustomizerSheet.swift
//  Grim
//
//  Created by rs on 26/10/2026.
//


//
//  CustomizerView.swift
//  Grim
//
//  "Customizer" sheet opened from the title page (next to Favorite).
//  Holds the settings that used to sit in the Episodes header:
//  • Thumbnails   – same dropdown as before: Auto (from title) / From IMDb ID…
//  • Season Layout – same alert as before: episodes per season, with Reset
//  • Trakt         – air dates & times (TraktAirSchedule.swift): match status, next episode, refresh, match by
//                    IMDb ID (the same pin Thumbnails and TVMaze use) and this show's air-time source
//                    (TVCalShowSource: Calendar Setting / Always Auto / Trakt / TVMaze)
//  The TMDB key is no longer typed here: a missing key opens API Manager on TMDB.
//

import SwiftUI
import UIKit

struct CustomizerSheet: View {
    let item: CatalogItem
    let detail: MediaDetail
    /// Called after the season layout was saved or reset, so the title page can reset its selection.
    let onLayoutChanged: () -> Void

    @Environment(StreamingHub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var tmdb = TMDBStore.shared
    @ObservedObject private var tvmaze = TVMazeStore.shared

    @State private var importing = false
    @State private var importNote: String?
    @State private var showKeyManager = false
    @State private var showIMDbAlert = false
    @State private var imdbText = ""
    @State private var pendingIMDb: String?
    @State private var showLayoutAlert = false
    @State private var layoutText = ""
    @State private var showTVMazeAlert = false
    @State private var tvmazeText = ""
    @State private var tvmazeBusy = false
    @State private var tvmazeNote: String?
    @State private var showBackdropPicker = false
    @State private var showLinkPicker = false
    @State private var autoBusy = false
    @State private var autoNote: String?
    @State private var layoutTick = 0   // bumped when the layout switch changes, so the rows re-read the store
    @State private var trakt: TraktAirSchedule?
    @State private var traktLoaded = false
    @State private var traktBusy = false
    @State private var traktNote: String?
    @State private var showTraktIMDbAlert = false
    @State private var traktIMDbText = ""
    /// IMDb ID just matched by hand; reported once the reload for it finishes.
    @State private var pendingTraktMatch: String?
    /// TV Calendar's per-show source pins (watched so the Trakt row updates).
    @AppStorage(TVCalShowSource.storageKey) private var pinsRaw = ""
    @AppStorage(TVCalSource.storageKey) private var calendarSourceRaw = TVCalSource.auto.rawValue

    var body: some View {
        ZStack {
            AppHeaderTheme.backgroundView()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    VStack(spacing: 10) {
                        if isSeries {
                            thumbnailsRow
                            autoLayoutRow
                            layoutRow
                            ignoreMissingRow
                            fillMissingRow
                            upcomingRow
                            tvmazeRow
                            traktRow
                        }
                        backdropRow
                        linkRow
                    }
                    Text("Thumbnails come from TMDB. Auto Layout reads the episodes per season from IMDb, TVMaze or TMDB and saves them as the Season Layout (Best match asks all three and takes the one that fits the add-on). Season Layout renumbers add-ons that list a show as one long season. Ignore Missing (beta) is for add-ons that only list the last episodes: they are matched to the end of the layout; Fill Missing Episodes also adds the earlier ones from TVMaze / TMDB (info only unless the show has an IMDb id). TVMaze supplies episode release dates and ratings. Trakt supplies exact air times (in your time zone) for the TV Calendar and upcoming episodes; Air Times From picks Trakt, TVMaze or both for this show. Backdrop is the title page and player background. Linked Source (beta) adds the streams of the same show from another add-on.")
                        .font(.system(size: 12))
                        .foregroundColor(BS.tertiary)
                        .padding(.horizontal, 4)
                }
                .padding(16)
            }
            .scrollIndicators(.hidden)
        }
        .preferredColorScheme(.dark)
        .task(id: tvmaze.generation) { if isSeries { await tvmaze.load(tvQuery) } }
        .task(id: knownIMDbID ?? "") { if isSeries { await loadTrakt(force: false) } }
        .sheet(isPresented: $showLinkPicker) {
            LinkedSourcePickerSheet(item: item, title: detail.name).environment(hub)
        }
        .sheet(isPresented: $showBackdropPicker) {
            BackdropPickerSheet(item: item, title: detail.name).environment(hub)
        }
        .alert("TVMaze Match", isPresented: $showTVMazeAlert) {
            TextField("tt1234567 or tvmaze.com link", text: $tvmazeText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button("Match") { matchTVMaze(tvmazeText) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Fix a wrong match with the show's IMDb ID or its tvmaze.com link.")
        }
        // No TMDB key: API Manager opens on TMDB; the import continues if a key is there when it closes.
        .sheet(isPresented: $showKeyManager, onDismiss: {
            if tmdb.hasKey { importThumbnails(detail, imdbID: pendingIMDb) }
        }) {
            APIManagerSheet(initial: .tmdb)
        }
        .alert("Trakt Match", isPresented: $showTraktIMDbAlert) {
            TextField("tt1234567 or IMDb link", text: $traktIMDbText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button("Match") { matchTrakt(traktIMDbText) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Fix a wrong match with the show's IMDb ID. It's the same ID Thumbnails and TVMaze use.")
        }
        .alert("IMDb ID", isPresented: $showIMDbAlert) {
            TextField("tt1234567 or IMDb link", text: $imdbText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button("Import") {
                if let id = OMDBStore.parseIMDbID(imdbText) { importThumbnails(detail, imdbID: id) }
                else { importNote = "That isn't a valid IMDb ID." }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Fetch this show's thumbnails from TMDB using its IMDb ID.")
        }
        .alert("Season Layout", isPresented: $showLayoutAlert) {
            TextField("29, 31", text: $layoutText)
                .keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
            Button("Save") { saveLayout() }
            if SeasonLayoutStore.shared.has(detail.id) {
                Button("Reset", role: .destructive) { resetLayout() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Episodes per season, comma separated. Example: 29, 31")
        }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                AppHeaderTheme.eyebrowText("CUSTOMIZER")
                Text(detail.name)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(2)
            }
            Spacer()
            Button { dismiss() } label: {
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

    /// The original Thumbnails dropdown, options unchanged.
    private var thumbnailsRow: some View {
        Menu {
            Button { importThumbnails(detail) } label: {
                Label("Auto (from title)", systemImage: "text.magnifyingglass")
            }
            Button {
                imdbText = tmdb.imdbOverride(for: detail.itemID) ?? OMDBStore.parseIMDbID(detail.itemID) ?? ""
                showIMDbAlert = true
            } label: {
                Label("From IMDb ID…", systemImage: "number")
            }
        } label: {
            rowLabel("photo.on.rectangle.angled", "Thumbnails",
                     importNote ?? "Import episode stills from TMDB") {
                if importing { ProgressView().tint(BS.link) }
                else { Image(systemName: "chevron.up.chevron.down").font(.system(size: 12, weight: .semibold)).foregroundColor(BS.tertiary) }
            }
        }
        .disabled(importing)
    }

    // MARK: Auto layout

    /// Regular episodes the add-on really lists (no specials, no generated / upcoming rows).
    private var addonEpisodeCount: Int {
        detail.episodes.filter { $0.season != 0 && !$0.isFiller }.count
    }

    /// IMDb id for IMDb lookups: pinned under Thumbnails, else the add-on's own, else TVMaze's.
    private var autoIMDbID: String? {
        knownIMDbID ?? tvmaze.show(for: tvQuery)?.imdbID
    }

    private var autoLayoutRow: some View {
        Menu {
            Button { runAutoLayout(nil) } label: {
                Label("Best Match (all sources)", systemImage: "wand.and.stars")
            }
            ForEach(SeasonLayoutAuto.Source.allCases) { source in
                Button { runAutoLayout(source) } label: {
                    Label("From \(source.rawValue)", systemImage: "arrow.down.circle")
                }
            }
        } label: {
            rowLabel("wand.and.stars", "Auto Layout",
                     autoNote ?? "Fetch episodes per season from IMDb, TVMaze or TMDB") {
                if autoBusy { ProgressView().tint(BS.link) }
                else { Image(systemName: "chevron.up.chevron.down").font(.system(size: 12, weight: .semibold)).foregroundColor(BS.tertiary) }
            }
        }
        .disabled(autoBusy)
    }

    private func flashAutoNote(_ text: String) {
        autoNote = text
        Task {
            try? await Task.sleep(for: .seconds(8))
            if autoNote == text { autoNote = nil }
        }
    }

    private func runAutoLayout(_ source: SeasonLayoutAuto.Source?) {
        guard !autoBusy else { return }
        autoBusy = true
        autoNote = nil
        let total = addonEpisodeCount
        Task {
            let outcome = await SeasonLayoutAuto.resolve(source, detail: detail, imdbID: autoIMDbID, total: total)
            autoBusy = false
            switch outcome {
            case .failure(let message):
                flashAutoNote(message)
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            case .success(let found):
                SeasonLayoutStore.shared.set(found.sizes, for: detail.id)
                afterLayoutChange()
                let list = found.sizes.map(String.init).joined(separator: ", ")
                if found.total == total {
                    flashAutoNote("\(found.source.rawValue): \(list) · fits all \(total) episodes.")
                } else if found.total > total {
                    flashAutoNote("\(found.source.rawValue): \(list). It lists \(found.total), the add-on \(total). If the add-on only has the last seasons, turn on Ignore Missing Episodes.")
                } else {
                    flashAutoNote("\(found.source.rawValue): \(list). It lists \(found.total), the add-on \(total); the last season takes the rest.")
                }
            }
        }
    }

    private var layoutRow: some View {
        Button {
            layoutText = savedLayoutText() ?? currentLayoutText()
            showLayoutAlert = true
        } label: {
            let _ = layoutTick
            let saved = savedLayoutText()
            rowLabel("list.number", "Season Layout",
                     saved.map { "Custom: \($0)" } ?? "Automatic: \(currentLayoutText())") {
                Image(systemName: "pencil").font(.system(size: 13, weight: .semibold)).foregroundColor(BS.tertiary)
            }
        }
        .buttonStyle(.plain)
    }

    /// Beta: the add-on lists only the last episodes of the layout; skip the seasons that are missing.
    private var ignoreMissingRow: some View {
        let _ = layoutTick
        let hasLayout = SeasonLayoutStore.shared.has(detail.id)
        let on = SeasonLayoutStore.shared.ignoresMissing(detail.id)
        return rowLabel("rectangle.badge.minus", "Ignore Missing Episodes",
                        !hasLayout ? "Beta. Save a Season Layout first."
                        : on ? "Beta · On: the add-on's episodes are matched to the end of the layout."
                             : "Beta · Off. Turn on if the add-on only has the last seasons.") {
            Toggle("", isOn: Binding(
                get: { on },
                set: { setIgnoreMissing($0) }
            ))
            .labelsHidden()
            .tint(BS.toggleTint)
            .disabled(!hasLayout)
        }
        .opacity(hasLayout ? 1 : 0.55)
    }

    /// Beta, under Ignore Missing: add the episodes the add-on doesn't list (info from TVMaze / TMDB).
    private var fillMissingRow: some View {
        let _ = layoutTick
        let ignoring = SeasonLayoutStore.shared.ignoresMissing(detail.id)
        let on = SeasonLayoutStore.shared.fillsMissing(detail.id)
        return rowLabel("rectangle.badge.plus", "Fill Missing Episodes",
                        !ignoring ? "Beta. Turn on Ignore Missing Episodes first."
                        : on ? "Beta · On: missing episodes are added with TVMaze / TMDB info. They play only if the add-on answers the IMDb id."
                             : "Beta · Off. Missing seasons are left out.") {
            Toggle("", isOn: Binding(
                get: { on },
                set: { setFillMissing($0) }
            ))
            .labelsHidden()
            .tint(BS.toggleTint)
            .disabled(!ignoring)
        }
        .opacity(ignoring ? 1 : 0.55)
    }

    /// Adds the episodes after the add-on's last one (from TVMaze), e.g. Ep7 while the add-on has 6.
    private var upcomingRow: some View {
        let _ = layoutTick
        let _ = pinsRaw
        let _ = calendarSourceRaw
        let on = UpcomingStore.shared.isOn(detail.id)
        let available = tvmaze.isEnabled || TraktConfig.isConfigured
        let from: String = {
            switch TVCalSource.effective(for: detail.itemID) {
            case .tvmaze: return "TVMaze"
            case .trakt: return "Trakt"
            case .auto: return tvmaze.isEnabled ? "TVMaze and Trakt" : "Trakt"
            }
        }()
        return rowLabel("calendar.badge.clock", "Show Upcoming Episodes",
                        !available ? "Needs TVMaze or Trakt. Turn TVMaze on in Discover › Metadata."
                        : on ? "On: episodes after the add-on's last one are listed from \(from), with their air date. Change the source under Trakt › Air Times From."
                             : "Off.") {
            Toggle("", isOn: Binding(
                get: { on },
                set: { UpcomingStore.shared.set($0, for: detail.id); afterLayoutChange() }
            ))
            .labelsHidden()
            .tint(BS.toggleTint)
            .disabled(!available)
        }
        .opacity(available ? 1 : 0.55)
    }

    private func setFillMissing(_ on: Bool) {
        SeasonLayoutStore.shared.setFillMissing(on, for: detail.id)
        afterLayoutChange()
    }

    private func setIgnoreMissing(_ on: Bool) {
        SeasonLayoutStore.shared.setIgnoreMissing(on, for: detail.id)
        afterLayoutChange()
    }

    /// Beta: borrow streams from the same show in another add-on (found by its own title, e.g. in Arabic).
    private var linkRow: some View {
        let link = hub.links.link(for: item.id)
        return Button { showLinkPicker = true } label: {
            rowLabel("link", "Linked Source",
                     link.map { "Beta · \($0.name) · " + [$0.addonName, $0.catalogName].compactMap { $0 }.joined(separator: " · ") }
                        ?? "Beta · Not linked. Add the same show's streams from another add-on.") {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundColor(BS.tertiary)
            }
        }
        .buttonStyle(.plain)
    }

    private var backdropRow: some View {
        Button { showBackdropPicker = true } label: {
            rowLabel("photo.on.rectangle.angled", "Backdrop",
                     hub.backdrops.has(item.id) ? "Custom" : "Automatic: TMDB or the add-on's own") {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundColor(BS.tertiary)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: TVMaze

    private var isSeries: Bool { detail.episodes.count > 1 }

    private var tvQuery: TVMazeQuery { tvmaze.query(showKey: detail.itemID, title: detail.name) }

    private var tvmazeRow: some View {
        Menu {
            Button { refreshTVMaze() } label: {
                Label("Refresh from TVMaze", systemImage: "arrow.clockwise")
            }
            if let imdb = knownIMDbID, !tvmaze.isPinned(for: tvQuery) {
                Button { matchTVMaze(imdb) } label: {
                    Label("Match with \(imdb)", systemImage: "bolt.fill")
                }
            }
            Button {
                tvmazeText = knownIMDbID ?? ""
                showTVMazeAlert = true
            } label: {
                Label("Match by IMDb ID or Link…", systemImage: "number")
            }
            if tvmaze.isPinned(for: tvQuery) {
                Button(role: .destructive) {
                    Task { await tvmaze.clearPin(for: tvQuery) }
                } label: {
                    Label("Use Automatic Match", systemImage: "arrow.uturn.backward")
                }
            }
        } label: {
            rowLabel("tv", "TVMaze", tvmazeSubtitle) {
                if tvmazeBusy { ProgressView().tint(BS.link) }
                else { Image(systemName: "chevron.up.chevron.down").font(.system(size: 12, weight: .semibold)).foregroundColor(BS.tertiary) }
            }
        }
        .disabled(!tvmaze.isEnabled || tvmazeBusy)
    }

    /// The IMDb id already known for this show: the one pinned under Thumbnails, else the add-on's own id.
    private var knownIMDbID: String? {
        tmdb.imdbOverride(for: detail.itemID) ?? OMDBStore.parseIMDbID(detail.itemID)
    }

    private var tvmazeSubtitle: String {
        if !tvmaze.isEnabled { return "Off. Turn it on in Discover › Metadata." }
        if let tvmazeNote { return tvmazeNote }
        if tvmazeBusy { return "Loading…" }
        guard let show = tvmaze.show(for: tvQuery) else { return "No match yet. Refresh, or match it by hand." }
        let count = tvmaze.episodes(for: tvQuery).filter { !$0.isSpecial }.count
        var bits = [show.name, "\(count) episodes"]
        if let r = show.ratingValue { bits.append(String(format: "★ %.1f", r)) }
        let how = tvmaze.isPinned(for: tvQuery) ? "Pinned" : (tvQuery.imdbID != nil ? "By IMDb ID" : "By title")
        return "\(how): " + bits.joined(separator: " · ")
    }

    private func flashTVMazeNote(_ text: String) {
        tvmazeNote = text
        Task {
            try? await Task.sleep(for: .seconds(4))
            if tvmazeNote == text { tvmazeNote = nil }
        }
    }

    private func refreshTVMaze() {
        guard !tvmazeBusy else { return }
        tvmazeBusy = true
        Task {
            await tvmaze.reload(tvQuery)
            tvmazeBusy = false
            let ok = tvmaze.show(for: tvQuery) != nil
            flashTVMazeNote(ok ? "Refreshed." : (tvmaze.lastError ?? "No match on TVMaze."))
            UINotificationFeedbackGenerator().notificationOccurred(ok ? .success : .warning)
        }
    }

    private func matchTVMaze(_ text: String) {
        guard !tvmazeBusy else { return }
        tvmazeBusy = true
        Task {
            let show = await tvmaze.pin(text, for: tvQuery)
            tvmazeBusy = false
            flashTVMazeNote(show.map { "Matched \($0.name)." } ?? (tvmaze.lastError ?? "Couldn't match that."))
            UINotificationFeedbackGenerator().notificationOccurred(show != nil ? .success : .warning)
        }
    }

    // MARK: Trakt

    private var traktRow: some View {
        let _ = pinsRaw
        let _ = calendarSourceRaw
        let configured = TraktConfig.isConfigured
        let pinned = TVCalShowSource.source(for: detail.itemID)
        let calendar = TVCalSource.current
        return Menu {
            Section("Air Times From") {
                Button { TVCalShowSource.set(nil, for: detail.itemID) } label: {
                    if pinned == nil { Label("Calendar Setting (\(calendar.title))", systemImage: "checkmark") }
                    else { Text("Calendar Setting (\(calendar.title))") }
                }
                ForEach(TVCalSource.allCases) { option in
                    Button { TVCalShowSource.set(option, for: detail.itemID) } label: {
                        if pinned == option { Label("Always \(option.title)", systemImage: "checkmark") }
                        else { Text("Always \(option.title)") }
                    }
                }
            }
            Section {
                Button { Task { await loadTrakt(force: true) } } label: {
                    Label("Refresh from Trakt", systemImage: "arrow.clockwise")
                }
                Button {
                    traktIMDbText = knownIMDbID ?? ""
                    showTraktIMDbAlert = true
                } label: {
                    Label("Match by IMDb ID…", systemImage: "number")
                }
            }
        } label: {
            rowLabel("clock", "Trakt", traktSubtitle(pinned: pinned)) {
                if traktBusy { ProgressView().tint(BS.link) }
                else { Image(systemName: "chevron.up.chevron.down").font(.system(size: 12, weight: .semibold)).foregroundColor(BS.tertiary) }
            }
        }
        .disabled(!configured || traktBusy)
        .opacity(configured ? 1 : 0.55)
    }

    private func traktSubtitle(pinned: TVCalSource?) -> String {
        guard TraktConfig.isConfigured else { return "Needs the Trakt client ID (TraktClientID in Info.plist)." }
        if let traktNote { return traktNote }
        if traktBusy || !traktLoaded { return "Loading…" }
        let source = "Air times: " + (pinned.map { "\($0.title) (this show)" } ?? "\(TVCalSource.current.title) (calendar)")
        guard let s = trakt else {
            return "No match on Trakt. Match it by IMDb ID. · " + source
        }
        var bits: [String] = [knownIMDbID != nil ? "By IMDb ID" : "By title"]
        if let n = s.network, !n.isEmpty { bits.append(n) }
        if let airs = Self.airsText(s.airs) { bits.append(airs) }
        let now = Date()
        if let next = s.episodes.filter({ ($0.firstAired ?? .distantPast) >= now })
            .min(by: { ($0.firstAired ?? now) < ($1.firstAired ?? now) }),
           let when = next.firstAired {
            bits.append("Next: S\(next.season) · E\(next.number), \(TraktAirText.short(when))")
        } else {
            bits.append("Nothing scheduled")
        }
        return bits.joined(separator: " · ") + "\n" + source
    }

    /// Trakt's slot as published, e.g. "Sundays 20:00 EST" (the network's own time zone).
    private static func airsText(_ airs: TraktAirSchedule.Airs?) -> String? {
        guard let airs, let day = airs.day, !day.isEmpty else { return nil }
        var text = day + "s"
        if let t = airs.time, !t.isEmpty { text += " " + t }
        if let tz = airs.timezone, !tz.isEmpty {
            text += " " + (TimeZone(identifier: tz)?.abbreviation() ?? tz)
        }
        return text
    }

    private func loadTrakt(force: Bool) async {
        guard TraktConfig.isConfigured, !traktBusy else { traktLoaded = true; return }
        traktBusy = true
        // Through the shared store, so the title page's upcoming rows update too.
        trakt = await TraktAirStore.shared.load(itemID: detail.itemID, title: detail.name, imdb: knownIMDbID, force: force)
        traktBusy = false
        traktLoaded = true
        if let id = pendingTraktMatch, id == knownIMDbID {
            pendingTraktMatch = nil
            flashTraktNote(trakt == nil ? "\(id) isn't on Trakt." : "Matched with \(id).")
            UINotificationFeedbackGenerator().notificationOccurred(trakt == nil ? .warning : .success)
        } else if force {
            flashTraktNote(trakt == nil ? "No match on Trakt." : "Refreshed.")
            UINotificationFeedbackGenerator().notificationOccurred(trakt == nil ? .warning : .success)
        }
    }

    /// Pins the IMDb ID for this show (shared with Thumbnails, TVMaze and the TV Calendar), then reloads Trakt.
    private func matchTrakt(_ text: String) {
        guard let id = OMDBStore.parseIMDbID(text) else {
            flashTraktNote("That isn't a valid IMDb ID.")
            return
        }
        let changed = knownIMDbID != id
        pendingTraktMatch = id
        tmdb.setIMDbOverride(id, for: detail.itemID)
        if changed {
            Task { await tvmaze.rematch(tvQuery) }   // the `.task(id: knownIMDbID)` reloads Trakt with the new ID
        } else {
            Task { await loadTrakt(force: true) }
        }
    }

    private func flashTraktNote(_ text: String) {
        traktNote = text
        Task {
            try? await Task.sleep(for: .seconds(4))
            if traktNote == text { traktNote = nil }
        }
    }

    private func rowLabel<T: View>(_ symbol: String, _ title: String, _ subtitle: String,
                                   @ViewBuilder trailing: () -> T) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(BS.link)
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundColor(BS.tertiary)
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            trailing()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(BS.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
        .contentShape(Rectangle())
    }

    // MARK: Season layout

    private func currentLayoutText() -> String {
        let regular = detail.episodes.filter { $0.season != 0 && !$0.isUpcoming }
        return Dictionary(grouping: regular, by: \.season)
            .sorted { $0.key < $1.key }
            .map { String($0.value.count) }
            .joined(separator: ", ")
    }

    /// The layout as the user typed it (before it was fitted to the add-on's episodes), e.g. "14, 34, 31".
    private func savedLayoutText() -> String? {
        SeasonLayoutStore.shared.savedSizes(for: detail.id).map { $0.map(String.init).joined(separator: ", ") }
    }

    private func saveLayout() {
        let sizes = layoutText
            .split(whereSeparator: { !$0.isNumber })
            .compactMap { Int($0) }
            .filter { $0 > 0 }
        guard !sizes.isEmpty else { return }
        SeasonLayoutStore.shared.set(sizes, for: detail.id)
        afterLayoutChange()
    }

    private func resetLayout() {
        SeasonLayoutStore.shared.clear(detail.id)
        afterLayoutChange()
    }

    private func afterLayoutChange() {
        layoutTick += 1
        onLayoutChanged()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    // MARK: TMDB thumbnails

    /// `imdbID` nil = automatic (clears any pinned ID); a value pins that IMDb ID for this show.
    private func importThumbnails(_ d: MediaDetail, imdbID manual: String? = nil) {
        guard tmdb.hasKey else { pendingIMDb = manual; showKeyManager = true; return }
        guard !importing else { return }
        importing = true
        importNote = nil
        let pinChanged = tmdb.imdbOverride(for: d.itemID) != manual
        tmdb.setIMDbOverride(manual, for: d.itemID)
        // TVMaze reuses the same IMDb ID: look the show up with it right away.
        if pinChanged { Task { await tvmaze.rematch(tvQuery) } }
        Task {
            let imdb = OMDBStore.parseIMDbID(d.itemID)
            for s in Set(d.episodes.map(\.season)).sorted() {
                await tmdb.reloadSeason(showKey: d.itemID, title: d.name, imdbID: imdb, season: s)
            }
            let counted = d.episodes.filter { !$0.isUpcoming }   // unaired rows have no still yet
            let got = counted.filter {
                tmdb.stillURL(showKey: d.itemID, imdbID: imdb, season: $0.season, episode: $0.number) != nil
            }.count
            importing = false
            if got > 0 {
                importNote = "Imported \(got) of \(counted.count) thumbnails" + (manual.map { " (\($0))." } ?? ".")
            } else {
                importNote = tmdb.lastError ?? "No thumbnails found on TMDB for this title."
            }
            UINotificationFeedbackGenerator().notificationOccurred(got > 0 ? .success : .warning)
        }
    }
}
