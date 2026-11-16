//
//  HomeSearchStore.swift
//  Grim
//
//  Created by rs on 12/11/2026.
//


//
//  BrowserHomeView.swift
//  Grim
//
//  New Home Screen for the in-app browser (shown on empty tabs).
//
//   • Full-screen wallpaper (built-in presets or a photo from the library)
//   • "N Tabs" pill (top left) and "…" menu (top right):
//       My Favorites · Search History · My Downloads
//       Change Wallpaper · Download Wallpaper
//       Settings · Scripts & Extensions
//   • "Grim" title, glass search bar with a working voice-search mic
//   • Recent Searches chips (not recorded in private tabs)
//   • Tapping the search bar switches to a focused layout that reuses
//     BrowserSuggestionEngine / BrowserSuggestionsPanel
//
//  Requires iOS 17+.
//  Info.plist keys needed:
//    NSMicrophoneUsageDescription, NSSpeechRecognitionUsageDescription,
//    NSPhotoLibraryAddUsageDescription (Download Wallpaper → Photos)
//

import SwiftUI
import PhotosUI
import Photos
import Speech
import AVFoundation

// MARK: - Colour helper

private extension Color {
    init(homeHex hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

// MARK: - Recent searches

@MainActor
final class HomeSearchStore: ObservableObject {
    static let shared = HomeSearchStore()
    private static let key = "home.recentSearches"
    private static let limit = 30

    @Published private(set) var items: [String]

    private init() {
        items = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
    }

    /// Real searches only: addresses ("example.com", "https://…") are not recorded.
    nonisolated static func isSearch(_ text: String) -> Bool {
        guard !text.isEmpty, !text.contains("://") else { return false }
        let hasSpace = text.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
        if !hasSpace && (text.contains(".") || text.lowercased().hasPrefix("localhost")) { return false }
        return true
    }

    func record(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isSearch(q) else { return }
        items.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
        items.insert(q, at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
        persist()
    }

    func remove(_ query: String) {
        items.removeAll { $0 == query }
        persist()
    }

    func clear() {
        items.removeAll()
        persist()
    }

    private func persist() {
        UserDefaults.standard.set(items, forKey: Self.key)
    }
}

// MARK: - Wallpaper

struct HomeWallpaperPreset: Identifiable, Equatable {
    let id: String
    let name: String
    let colors: [Color]
    let glow: Color
}

@MainActor
final class HomeWallpaperStore: ObservableObject {
    static let shared = HomeWallpaperStore()
    static let customID = "custom"

    static let presets: [HomeWallpaperPreset] = [
        .init(id: "forest",   name: "Forest",   colors: [Color(homeHex: 0x07110A), Color(homeHex: 0x14260F), Color(homeHex: 0x2B3A1A)], glow: Color(homeHex: 0x7A8F3A)),
        .init(id: "dusk",     name: "Dusk",     colors: [Color(homeHex: 0x120A1E), Color(homeHex: 0x2A1238), Color(homeHex: 0x5A2A3A)], glow: Color(homeHex: 0xE0764A)),
        .init(id: "ocean",    name: "Ocean",    colors: [Color(homeHex: 0x04101C), Color(homeHex: 0x08294A), Color(homeHex: 0x0F5A73)], glow: Color(homeHex: 0x35B6D8)),
        .init(id: "ember",    name: "Ember",    colors: [Color(homeHex: 0x140806), Color(homeHex: 0x3A120A), Color(homeHex: 0x6E2A12)], glow: Color(homeHex: 0xFF7A3D)),
        .init(id: "aurora",   name: "Aurora",   colors: [Color(homeHex: 0x050C16), Color(homeHex: 0x0C2A2E), Color(homeHex: 0x2A1E4A)], glow: Color(homeHex: 0x4AE0B0)),
        .init(id: "graphite", name: "Graphite", colors: [Color(homeHex: 0x08080A), Color(homeHex: 0x16161A), Color(homeHex: 0x2A2A30)], glow: Color(homeHex: 0x8A8A9A))
    ]

    private static let defaultsKey = "home.wallpaper.id"

    @Published private(set) var selectedID: String
    @Published private(set) var customImage: UIImage?
    /// Bumped when the custom photo is replaced, so the background cross-fades.
    @Published private(set) var revision = 0

    private let fileURL: URL

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("HomeWallpaper.jpg")
        let image = UIImage(contentsOfFile: url.path)
        let saved = UserDefaults.standard.string(forKey: Self.defaultsKey) ?? "forest"
        fileURL = url
        customImage = image
        selectedID = (saved == Self.customID && image == nil) ? "forest" : saved
    }

    var preset: HomeWallpaperPreset? { Self.presets.first { $0.id == selectedID } }

    var name: String {
        selectedID == Self.customID ? "My Photo" : (preset?.name ?? "")
    }

    func select(_ id: String) {
        guard id != Self.customID || customImage != nil else { return }
        selectedID = id
        UserDefaults.standard.set(id, forKey: Self.defaultsKey)
    }

    /// Stores a picked photo (downscaled) and makes it the wallpaper.
    @discardableResult
    func setCustom(_ data: Data) -> Bool {
        guard let source = UIImage(data: data) else { return false }
        let image = Self.downscale(source, maxSide: 2000)
        guard let jpeg = image.jpegData(compressionQuality: 0.85),
              (try? jpeg.write(to: fileURL, options: .atomic)) != nil else { return false }
        customImage = image
        revision += 1
        select(Self.customID)
        return true
    }

    /// The wallpaper without the darkening overlay, for "Download Wallpaper".
    func exportImage() -> UIImage? {
        if selectedID == Self.customID { return customImage }
        guard let preset else { return nil }
        let renderer = ImageRenderer(content: HomeWallpaperArt(preset: preset).frame(width: 390, height: 844))
        renderer.scale = 3
        return renderer.uiImage
    }

    private static func downscale(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxSide else { return image }
        let ratio = maxSide / longest
        let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

/// Gradient + soft glows + bokeh dots, in the mood of the reference photo.
struct HomeWallpaperArt: View {
    let preset: HomeWallpaperPreset

    private let bokeh: [(x: CGFloat, y: CGFloat, r: CGFloat, a: Double)] = [
        (0.18, 0.12, 70, 0.10), (0.42, 0.20, 46, 0.08), (0.75, 0.14, 90, 0.09),
        (0.90, 0.30, 40, 0.07), (0.10, 0.38, 56, 0.06), (0.60, 0.08, 30, 0.08)
    ]

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                LinearGradient(colors: preset.colors, startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [preset.glow.opacity(0.50), .clear],
                               center: UnitPoint(x: 0.2, y: 0.12), startRadius: 0, endRadius: h * 0.45)
                RadialGradient(colors: [preset.glow.opacity(0.35), .clear],
                               center: UnitPoint(x: 0.85, y: 0.72), startRadius: 0, endRadius: h * 0.40)
                ForEach(Array(bokeh.enumerated()), id: \.offset) { _, b in
                    Circle()
                        .fill(Color.white.opacity(b.a))
                        .frame(width: b.r * 2, height: b.r * 2)
                        .blur(radius: 6)
                        .position(x: w * b.x, y: h * b.y)
                }
            }
        }
    }
}

struct HomeWallpaperBackground: View {
    @ObservedObject var store: HomeWallpaperStore

    var body: some View {
        ZStack {
            Color.black
            Group {
                if store.selectedID == HomeWallpaperStore.customID, let image = store.customImage {
                    GeometryReader { geo in
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                    }
                } else if let preset = store.preset {
                    HomeWallpaperArt(preset: preset)
                }
            }
            .id("\(store.selectedID)-\(store.revision)")
            .transition(.opacity)
        }
        .overlay(
            LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0.28), .black.opacity(0.62)],
                           startPoint: .top, endPoint: .bottom)
        )
        .animation(.easeInOut(duration: 0.35), value: store.selectedID)
        .animation(.easeInOut(duration: 0.35), value: store.revision)
        .ignoresSafeArea()
    }
}

// MARK: - Wallpaper picker sheet

struct HomeWallpaperSheet: View {
    @ObservedObject var store: HomeWallpaperStore
    @Environment(\.dismiss) private var dismiss
    @State private var pickerItem: PhotosPickerItem?
    @State private var failed = false

    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        tile(selected: false) {
                            ZStack {
                                Color.white.opacity(0.06)
                                VStack(spacing: 8) {
                                    Image(systemName: "photo.on.rectangle.angled")
                                        .font(.system(size: 24, weight: .medium))
                                        .foregroundStyle(Design.signatureGradient)
                                    Text("Photos")
                                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                                        .foregroundColor(.white.opacity(0.8))
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)

                    if let custom = store.customImage {
                        Button { store.select(HomeWallpaperStore.customID) } label: {
                            tile(selected: store.selectedID == HomeWallpaperStore.customID) {
                                Color.clear.overlay(
                                    Image(uiImage: custom).resizable().scaledToFill()
                                )
                                .overlay(alignment: .bottomLeading) { label("My Photo") }
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    ForEach(HomeWallpaperStore.presets) { preset in
                        Button { store.select(preset.id) } label: {
                            tile(selected: store.selectedID == preset.id) {
                                HomeWallpaperArt(preset: preset)
                                    .overlay(alignment: .bottomLeading) { label(preset.name) }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
            .background(
                LinearGradient(colors: [Design.backgroundTop, Design.backgroundBottom],
                               startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            )
            .navigationTitle("Wallpaper")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
            }
            .alert("Couldn't use that photo", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                await MainActor.run {
                    if let data, store.setCustom(data) {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    } else {
                        failed = true
                    }
                    pickerItem = nil
                }
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .foregroundColor(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.black.opacity(0.45), in: Capsule())
            .padding(8)
    }

    private func tile<Content: View>(selected: Bool, @ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity)
            .aspectRatio(0.62, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(selected ? AnyShapeStyle(Design.signatureGradient) : AnyShapeStyle(Color.white.opacity(0.1)),
                            lineWidth: selected ? 2.5 : 1)
            )
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundColor(Design.cyan)
                        .background(Circle().fill(Color.black.opacity(0.6)))
                        .padding(8)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - Search history sheet

struct HomeSearchHistorySheet: View {
    @ObservedObject var store: HomeSearchStore
    let onSelect: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(colors: [Design.backgroundTop, Design.backgroundBottom],
                               startPoint: .top, endPoint: .bottom).ignoresSafeArea()

                if store.items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(Design.signatureGradient)
                        Text("No searches yet")
                            .font(Design.display(16))
                            .foregroundColor(Design.textPrimary)
                        Text("Searches from the home screen show up here. Private tabs are never saved.")
                            .font(.system(size: 12))
                            .foregroundColor(Design.textTertiary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                    }
                } else {
                    List {
                        ForEach(store.items, id: \.self) { query in
                            Button {
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { onSelect(query) }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "clock")
                                        .font(.system(size: 14))
                                        .foregroundColor(Design.textTertiary)
                                    Text(query)
                                        .font(.system(size: 16, design: .rounded))
                                        .foregroundColor(Design.textPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .listRowBackground(Design.cardFill)
                            .swipeActions {
                                Button(role: .destructive) { store.remove(query) } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .navigationTitle("Search History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                if !store.items.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Clear") { confirmClear = true }
                    }
                }
            }
            .confirmationDialog("Clear all searches?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear Search History", role: .destructive) { store.clear() }
                Button("Cancel", role: .cancel) {}
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Voice search

@MainActor
final class VoiceSearch: ObservableObject {
    @Published private(set) var isListening = false
    @Published private(set) var transcript = ""
    @Published var errorMessage: String?
    /// Called with the final text when listening ends.
    var onResult: ((String) -> Void)?

    private let recognizer = SFSpeechRecognizer(locale: Locale.current)
    private let audio = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTask: Task<Void, Never>?

    func toggle() {
        if isListening { finish(deliver: true) } else { requestAccessAndStart() }
    }

    func cancel() { if isListening { finish(deliver: false) } }

    private func requestAccessAndStart() {
        SFSpeechRecognizer.requestAuthorization { status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard status == .authorized else {
                    self.errorMessage = "Allow Speech Recognition in Settings to search by voice"
                    return
                }
                let granted = await AVAudioApplication.requestRecordPermission()
                guard granted else {
                    self.errorMessage = "Allow Microphone access in Settings to search by voice"
                    return
                }
                self.begin()
            }
        }
    }

    private func begin() {
        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "Voice search isn't available right now"
            return
        }
        transcript = ""
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            request = req

            let input = audio.inputNode
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
                req.append(buffer)
            }
            audio.prepare()
            try audio.start()

            task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self, self.isListening else { return }
                    if let result {
                        self.transcript = result.bestTranscription.formattedString
                        self.armSilenceTimer()
                        if result.isFinal { self.finish(deliver: true) }
                    } else if error != nil {
                        self.finish(deliver: true)
                    }
                }
            }
            isListening = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            armSilenceTimer(initial: true)
        } catch {
            errorMessage = "Couldn't start the microphone"
            teardown()
        }
    }

    /// Ends the session after a short pause in speech (longer wait before the first word).
    private func armSilenceTimer(initial: Bool = false) {
        silenceTask?.cancel()
        silenceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: initial ? 6_000_000_000 : 1_600_000_000)
            guard !Task.isCancelled else { return }
            self?.finish(deliver: true)
        }
    }

    private func finish(deliver: Bool) {
        guard isListening else { return }
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        teardown()
        if deliver, !text.isEmpty { onResult?(text) }
    }

    private func teardown() {
        silenceTask?.cancel()
        silenceTask = nil
        if audio.isRunning { audio.stop() }
        audio.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        isListening = false
        BackgroundMedia.activateSession()   // back to the playback session
    }
}

// MARK: - Flow layout (recent search chips)

private struct HomeFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, width: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x + size.width > maxWidth && x > 0 {
                x = 0; y += rowHeight + spacing; rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            width = max(width, x - spacing)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX && x > bounds.minX {
                x = bounds.minX; y += rowHeight + spacing; rowHeight = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Home view

struct BrowserHomeView: View {
    @ObservedObject var viewModel: BrowserViewModel
    /// Height of the host app's tab bar (keeps the wallpaper caption clear of it).
    var bottomInset: CGFloat = 0
    let onShowTabs: () -> Void
    let onShowFavorites: () -> Void
    let onShowDownloads: () -> Void
    let onShowSettings: () -> Void

    @ObservedObject private var wallpaper = HomeWallpaperStore.shared
    @ObservedObject private var searches = HomeSearchStore.shared
    @StateObject private var suggestions = BrowserSuggestionEngine()
    @StateObject private var voice = VoiceSearch()

    @State private var text = ""
    @FocusState private var focused: Bool
    @State private var showWallpapers = false
    @State private var showSearchHistory = false
    @State private var showScripts = false
    @State private var toast: (text: String, icon: String, ok: Bool)?

    private var isPrivate: Bool { viewModel.activeTabIsIncognito }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                HomeWallpaperBackground(store: wallpaper)

                VStack(spacing: 0) {
                    if !focused {
                        topBar
                            .padding(.horizontal, 20)
                            .padding(.top, 8)
                            .transition(.opacity)

                        Color.clear.frame(height: max(geo.size.height * 0.17, 40))

                        titleBlock
                            .padding(.bottom, 22)
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }

                    searchRow
                        .padding(.horizontal, 20)
                        .padding(.top, focused ? 10 : 0)

                    if focused {
                        BrowserSuggestionsPanel(
                            engine: suggestions,
                            query: text,
                            onSelect: selectSuggestion,
                            onFill: { text = $0.fillText },
                            onDismiss: { focused = false }
                        )
                        .padding(.top, 10)
                        .transition(.opacity)
                    } else {
                        ScrollView(showsIndicators: false) {
                            VStack(spacing: 28) {
                                HomeFavoritesSection(
                                    onOpen: { url in viewModel.open(url) },
                                    onOpenInNewTab: { url in
                                        viewModel.newTab(startURL: url.absoluteString, incognito: isPrivate)
                                    },
                                    onOpenPrivate: { url in
                                        viewModel.newTab(startURL: url.absoluteString, incognito: true)
                                    }
                                )
                                recentSearches
                            }
                            .padding(.horizontal, 20)
                            .padding(.top, 28)
                            .padding(.bottom, 12)
                        }
                        .scrollDismissesKeyboard(.interactively)
                        .transition(.opacity)

                        Text(wallpaper.name)
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .tracking(0.6)
                            .foregroundColor(.white.opacity(0.28))
                            .padding(.bottom, bottomInset > 0 ? bottomInset + 6 : 18)
                    }
                }

                if viewModel.isLoading {
                    Capsule()
                        .fill(Design.signatureGradient)
                        .frame(width: geo.size.width * max(viewModel.loadingProgress, 0.06), height: 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .animation(.easeOut(duration: 0.2), value: viewModel.loadingProgress)
                }

                if let toast {
                    toastPill(toast)
                        .padding(.top, 62)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: focused)
        .onAppear {
            voice.onResult = { result in
                text = result
                submit(result)
            }
        }
        .onChange(of: focused) { _, isFocused in
            if isFocused { suggestions.update(query: text) } else { suggestions.cancel() }
        }
        .onChange(of: text) { _, newValue in
            if focused { suggestions.update(query: newValue) }
        }
        .onChange(of: voice.transcript) { _, newValue in
            if voice.isListening { text = newValue }
        }
        .onChange(of: voice.errorMessage) { _, message in
            guard let message else { return }
            showToast(message, icon: "mic.slash.fill", ok: false)
            voice.errorMessage = nil
        }
        .sheet(isPresented: $showWallpapers) { HomeWallpaperSheet(store: wallpaper) }
        .sheet(isPresented: $showSearchHistory) {
            HomeSearchHistorySheet(store: searches) { submit($0) }
        }
        .sheet(isPresented: $showScripts) {
            NavigationStack { UserScriptsPage() }
                .preferredColorScheme(.dark)
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onShowTabs()
            } label: {
                HStack(spacing: 7) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(Color.white.opacity(0.6), lineWidth: 1.4)
                            .frame(width: 20, height: 18)
                        Text("\(viewModel.tabs.count)")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundColor(.white.opacity(0.85))
                    }
                    Text("Tabs")
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundColor(.white.opacity(0.6))
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Color.white.opacity(0.08), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.06), lineWidth: 1))
            }
            .buttonStyle(.plain)

            Spacer()

            moreMenu
        }
    }

    private var moreMenu: some View {
        Menu {
            Button { onShowFavorites() } label: { Label("My Favorites", systemImage: "bookmark") }
            Button { showSearchHistory = true } label: { Label("Search History", systemImage: "clock.arrow.circlepath") }
            Button { onShowDownloads() } label: { Label("My Downloads", systemImage: "arrow.down.circle") }
            Divider()
            Button { showWallpapers = true } label: { Label("Change Wallpaper", systemImage: "sparkles") }
            Button { downloadWallpaper() } label: { Label("Download Wallpaper", systemImage: "square.and.arrow.down") }
            Divider()
            Button { onShowSettings() } label: { Label("Settings", systemImage: "gearshape") }
            Button { showScripts = true } label: { Label("Scripts & Extensions", systemImage: "puzzlepiece.extension") }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(.white.opacity(0.75))
                .frame(width: 36, height: 36)
                .background(Color.white.opacity(0.08), in: Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.06), lineWidth: 1))
                .contentShape(Circle())
        }
    }

    // MARK: Title + search

    private var titleBlock: some View {
        VStack(spacing: 8) {
            Text("Grim")
                .font(.system(size: 44, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .shadow(color: .black.opacity(0.35), radius: 10, y: 3)

            if isPrivate {
                HStack(spacing: 5) {
                    Image(systemName: "eyeglasses").font(.system(size: 11, weight: .semibold))
                    Text("PRIVATE TAB")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .tracking(0.8)
                }
                .foregroundColor(Design.sky)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Design.sky.opacity(0.16), in: Capsule())
            }
        }
    }

    private var searchRow: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(.white.opacity(0.55))

                TextField("", text: $text,
                          prompt: Text("Search or enter URL").foregroundColor(.white.opacity(0.4)))
                    .focused($focused)
                    .font(.system(size: 17))
                    .foregroundColor(.white)
                    .tint(Design.cyan)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.webSearch)
                    .submitLabel(.go)
                    .onSubmit { submit(text) }

                if !text.isEmpty {
                    Button { text = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundColor(.white.opacity(0.35))
                    }
                    .buttonStyle(.plain)
                    .transition(.scale.combined(with: .opacity))
                }

                Rectangle()
                    .fill(Color.white.opacity(0.15))
                    .frame(width: 1, height: 18)

                Button {
                    focused = false
                    voice.toggle()
                } label: {
                    Image(systemName: voice.isListening ? "waveform" : "mic.fill")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(voice.isListening ? Design.cyan : .white.opacity(0.6))
                        .symbolEffect(.variableColor.iterative, isActive: voice.isListening)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(voice.isListening ? "Stop voice search" : "Voice search")
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
            .background(Capsule().fill(Color.white.opacity(0.10)))
            .background(.ultraThinMaterial.opacity(0.5), in: Capsule())
            .overlay(
                Capsule().stroke(
                    focused || voice.isListening
                        ? AnyShapeStyle(Design.signatureGradient)
                        : AnyShapeStyle(Color.white.opacity(0.08)),
                    lineWidth: focused || voice.isListening ? 1.5 : 1)
            )
            .shadow(color: Design.cyan.opacity(focused || voice.isListening ? 0.22 : 0), radius: 12, y: 2)
            .contentShape(Capsule())
            .onTapGesture { if !focused { focused = true } }

            if focused {
                Button("Cancel") {
                    text = ""
                    focused = false
                }
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundColor(Design.cyan)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }

    // MARK: Recent searches

    @ViewBuilder
    private var recentSearches: some View {
        if isPrivate {
            Text("Searches in private tabs aren't saved.")
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.35))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 6)
        } else if !searches.items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Recent Searches")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                    Spacer()
                    Button("Clear") {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation { searches.clear() }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.35))
                }
                .padding(.horizontal, 6)

                HomeFlowLayout(spacing: 8) {
                    ForEach(searches.items.prefix(8), id: \.self) { query in
                        chip(query)
                    }
                }
            }
        }
    }

    private func chip(_ query: String) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            submit(query)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "clock")
                    .font(.system(size: 11, weight: .medium))
                Text(query)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(.white.opacity(0.78))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: 240)
            .background(Capsule().fill(Color.white.opacity(0.09)))
            .overlay(Capsule().stroke(Color.white.opacity(0.07), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) { withAnimation { searches.remove(query) } } label: {
                Label("Remove", systemImage: "trash")
            }
        }
    }

    // MARK: Actions

    private func submit(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !isPrivate { searches.record(trimmed) }
        viewModel.addressText = trimmed
        viewModel.submitAddress()
        text = ""
        focused = false
    }

    private func selectSuggestion(_ suggestion: BrowserSuggestion) {
        UISelectionFeedbackGenerator().selectionChanged()
        if let url = suggestion.url {
            viewModel.addressText = url.absoluteString
            viewModel.open(url)
            text = ""
            focused = false
        } else {
            submit(suggestion.fillText)
        }
    }

    private func downloadWallpaper() {
        guard let image = wallpaper.exportImage() else {
            showToast("Couldn't prepare the wallpaper", icon: "exclamationmark.triangle.fill", ok: false)
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    showToast("Allow Photos access in Settings", icon: "photo.badge.exclamationmark", ok: false)
                }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }, completionHandler: { success, _ in
                DispatchQueue.main.async {
                    if success {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        showToast("Wallpaper saved to Photos", icon: "checkmark.circle.fill", ok: true)
                    } else {
                        showToast("Couldn't save the wallpaper", icon: "exclamationmark.triangle.fill", ok: false)
                    }
                }
            })
        }
    }

    // MARK: Toast

    private func showToast(_ message: String, icon: String, ok: Bool) {
        withAnimation { toast = (message, icon, ok) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            withAnimation { toast = nil }
        }
    }

    private func toastPill(_ toast: (text: String, icon: String, ok: Bool)) -> some View {
        HStack(spacing: 7) {
            Image(systemName: toast.icon).font(.system(size: 12, weight: .bold))
            Text(toast.text)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .lineLimit(1)
        }
        .foregroundColor(toast.ok ? .green : .orange)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
    }
}
