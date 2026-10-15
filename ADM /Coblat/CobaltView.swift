//
//  doesn.swift
//  Wz
//
//  Created by rs on 13/10/2026.
//


//
//  CobaltView.swift
//  Cobalt sheet for the Download Manager — paste a social/video link, pick
//  Auto / Audio / Mute, and the resolved file(s) land in the same queue as
//  every other download (MultipartDownloadEngine). Styled with the ADM
//  `Design` system from DownloadManagerView.swift.
//

import SwiftUI
import UIKit

// MARK: - Design additions (semantic colors the ADM Design enum doesn't define)

extension Design {
    static let success = Color(red: 0.42, green: 0.85, blue: 0.55)
    static let danger = Color(red: 0.95, green: 0.35, blue: 0.35)
}

/// Same glow backdrop DownloadManagerView uses, for sheets presented over it.
struct CobaltBackdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Design.backgroundTop, Design.backgroundBottom], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            Circle()
                .fill(Design.cyan.opacity(0.16))
                .frame(width: 340, height: 340)
                .blur(radius: 120)
                .offset(x: -140, y: -320)
            Circle()
                .fill(Design.violet.opacity(0.14))
                .frame(width: 300, height: 300)
                .blur(radius: 120)
                .offset(x: 150, y: -180)
        }
    }
}

// MARK: - View model

@MainActor
final class CobaltViewModel: ObservableObject {

    enum Phase: Equatable {
        case idle
        case resolving
        case added(Int)
        case failed(String)
    }

    struct TurnstileItem: Identifiable {
        let id = UUID()
        let challenge: CobaltTurnstileRequiredError
    }

    @Published var input: String
    @Published private(set) var phase: Phase = .idle
    @Published var pickerFiles: [CobaltFile] = []
    @Published var showPicker = false
    @Published var showInstanceSheet = false
    @Published var turnstileItem: TurnstileItem?

    let engine: MultipartDownloadEngine
    private var lastRequest: (url: String, options: CobaltOptions)?
    private var task: Task<Void, Never>?

    init(engine: MultipartDownloadEngine, initialURL: String?) {
        self.engine = engine
        self.input = initialURL ?? ""
    }

    private func normalized(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        let full = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: full),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, host.contains(".") else { return nil }
        return full
    }

    var canSubmit: Bool { normalized(input) != nil && phase != .resolving }

    func submit(options: CobaltOptions) {
        guard let url = normalized(input) else {
            phase = .failed("That doesn't look like a link.")
            return
        }
        guard (try? CobaltAPI.resolveInstanceURL()) != nil else {
            phase = .failed(CobaltError.notConfigured.localizedDescription)
            showInstanceSheet = true
            return
        }
        run(url: url, options: options)
    }

    /// Called after the Turnstile sheet succeeds — CobaltAPI cached the token.
    func retryAfterSolve() {
        guard let last = lastRequest else { return }
        run(url: last.url, options: last.options)
    }

    func cancel() {
        task?.cancel()
        task = nil
        phase = .idle
    }

    func dismissStatus() {
        if phase != .resolving { phase = .idle }
    }

    private func run(url: String, options: CobaltOptions) {
        task?.cancel()
        lastRequest = (url, options)
        phase = .resolving
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let base = try CobaltAPI.resolveInstanceURL()
                let result = try await CobaltAPI.resolve(url: url, baseURL: base, options: options)
                if Task.isCancelled { return }
                self.handle(result)
            } catch let challenge as CobaltTurnstileRequiredError {
                if Task.isCancelled { return }
                self.phase = .idle
                self.turnstileItem = TurnstileItem(challenge: challenge)
            } catch {
                if Task.isCancelled { return }
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    private func handle(_ result: CobaltResult) {
        if result.files.count == 1 {
            enqueue(result.files)
        } else {
            pickerFiles = result.files
            phase = .idle
            showPicker = true
        }
    }

    /// Hands the resolved direct URLs to the shared queue.
    func enqueue(_ files: [CobaltFile]) {
        guard !files.isEmpty else { return }
        for file in files {
            engine.enqueue(url: file.url, suggestedFilename: file.filename)
        }
        input = ""
        showPicker = false
        phase = .added(files.count)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

// MARK: - Main sheet

struct CobaltView: View {
    @StateObject private var vm: CobaltViewModel
    @Environment(\.dismiss) private var dismiss

    @AppStorage(CobaltDefaults.instance) private var instance = ""
    @AppStorage(CobaltDefaults.mode) private var mode: CobaltMode = .auto
    @AppStorage(CobaltDefaults.quality) private var quality: CobaltQuality = .p1080
    @AppStorage(CobaltDefaults.audioFormat) private var audioFormat: CobaltAudioFormat = .best

    @FocusState private var linkFocused: Bool
    @Namespace private var modeNamespace

    /// Pass the app-wide engine so Cobalt downloads land in the same queue.
    /// `autoStart` resolves the link as soon as the sheet appears (used for shared links).
    private let autoStart: Bool

    init(engine: MultipartDownloadEngine, initialURL: String? = nil, autoStart: Bool = false) {
        _vm = StateObject(wrappedValue: CobaltViewModel(engine: engine, initialURL: initialURL))
        self.autoStart = autoStart
    }

    private var options: CobaltOptions {
        CobaltOptions(mode: mode, quality: quality, audioFormat: audioFormat)
    }

    private var instanceHost: String? {
        instance.isEmpty ? nil : (URL(string: instance)?.host ?? instance)
    }

    var body: some View {
        ZStack {
            CobaltBackdrop()

            ScrollView {
                VStack(spacing: 0) {
                    header
                    linkBar
                    optionsCard
                    instanceCard
                    statusBanner
                    downloadButton
                    footer
                }
                .padding(.bottom, 40)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .preferredColorScheme(.dark)
        .task {
            if autoStart, vm.canSubmit { submit() }
        }
        .sheet(isPresented: $vm.showInstanceSheet) {
            CobaltInstanceSheet()
        }
        .sheet(item: $vm.turnstileItem) { item in
            CobaltTurnstileSheet(baseURL: item.challenge.baseURL,
                                 widgetOrigin: item.challenge.widgetOrigin,
                                 sitekey: item.challenge.sitekey) {
                vm.retryAfterSolve()
            }
        }
        .sheet(isPresented: $vm.showPicker) {
            CobaltPickerSheet(files: vm.pickerFiles) { vm.enqueue($0) }
        }
    }

    private func submit() {
        linkFocused = false
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        vm.submit(options: options)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("COBALT")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(Design.signatureGradient)
                    .tracking(1.5)
                Text("Save Media")
                    .font(Design.display(32, weight: .heavy))
                    .foregroundColor(Design.textPrimary)
            }
            Spacer()
            HStack(spacing: 10) {
                circleButton("server.rack") { vm.showInstanceSheet = true }
                circleButton("xmark") { dismiss() }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 4)
    }

    private func circleButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            ZStack {
                Circle().fill(Design.cardFill)
                Circle().stroke(Design.cardStroke, lineWidth: 1)
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Design.textSecondary)
            }
            .frame(width: 42, height: 42)
        }
        .buttonStyle(.plain)
    }

    // MARK: Link bar

    private var linkBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "link")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Design.textTertiary)

            TextField("Paste a YouTube, TikTok, Instagram link…", text: $vm.input)
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(Design.textPrimary)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .focused($linkFocused)
                .submitLabel(.go)
                .onSubmit(submit)

            if vm.input.isEmpty {
                Button {
                    if let text = UIPasteboard.general.string {
                        vm.input = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Design.textSecondary)
                }
                .buttonStyle(.plain)
            } else {
                Button { vm.input = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundColor(Design.textTertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Design.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous)
                .stroke(Design.cardStroke, lineWidth: 1)
        )
        .padding(.horizontal, 20)
        .padding(.top, 14)
    }

    // MARK: Options

    private var optionsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionLabel("DOWNLOAD AS")

            HStack(spacing: 8) {
                ForEach(CobaltMode.allCases) { modePill($0) }
                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                if mode == .audio {
                    Menu {
                        Picker("Format", selection: $audioFormat) {
                            ForEach(CobaltAudioFormat.allCases) { Text($0.title).tag($0) }
                        }
                    } label: {
                        optionChip(icon: "waveform", title: "FORMAT", value: audioFormat.title)
                    }
                } else {
                    Menu {
                        Picker("Quality", selection: $quality) {
                            ForEach(CobaltQuality.allCases) { Text($0.title).tag($0) }
                        }
                    } label: {
                        optionChip(icon: "slider.horizontal.3", title: "QUALITY", value: quality.title)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Design.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous)
                .stroke(Design.cardStroke, lineWidth: 1)
        )
        .padding(.horizontal, 20)
        .padding(.top, 14)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundStyle(Design.signatureGradient)
            .tracking(1.2)
    }

    /// Same pill language as the Download Manager's category selector.
    private func modePill(_ item: CobaltMode) -> some View {
        let isSelected = mode == item
        return HStack(spacing: 6) {
            Image(systemName: item.icon)
                .font(.system(size: 11, weight: .semibold))
            Text(item.title)
                .font(.system(.caption, design: .rounded).weight(.bold))
        }
        .foregroundColor(isSelected ? .black : Design.textSecondary)
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background {
            if isSelected {
                Capsule()
                    .fill(Color.white)
                    .shadow(color: Design.cyan.opacity(0.5), radius: 10, y: 4)
                    .matchedGeometryEffect(id: "modePill", in: modeNamespace)
            } else {
                Capsule()
                    .fill(Design.cardFill)
                    .overlay(Capsule().stroke(Design.cardStroke, lineWidth: 1))
            }
        }
        .contentShape(Capsule())
        .onTapGesture {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { mode = item }
        }
    }

    private func optionChip(icon: String, title: String, value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Design.cyan)
            Text(title)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(Design.textTertiary)
                .tracking(0.8)
            Text(value)
                .font(Design.mono(12, weight: .bold))
                .foregroundColor(Design.textPrimary)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(Design.textTertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Design.cardFill)
        .clipShape(Capsule())
        .overlay(Capsule().stroke(Design.cardStroke, lineWidth: 1))
    }

    // MARK: Instance card

    private var instanceCard: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            vm.showInstanceSheet = true
        } label: {
            HStack(spacing: 13) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Design.signatureGradient.opacity(0.9))
                    Image(systemName: "server.rack")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                }
                .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 4) {
                    Text("INSTANCE")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(Design.textTertiary)
                        .tracking(0.8)
                    Text(instanceHost ?? "Choose an instance")
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .foregroundColor(instanceHost == nil ? Design.cyan : Design.textPrimary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(Design.textTertiary)
            }
            .padding(13)
            .background(Design.cardFill)
            .clipShape(RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous)
                    .stroke(instanceHost == nil ? AnyShapeStyle(Design.signatureGradient) : AnyShapeStyle(Design.cardStroke),
                            lineWidth: instanceHost == nil ? 1.4 : 1)
            )
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.top, 14)
    }

    // MARK: Status banner (same anatomy as the clipboard banner)

    @ViewBuilder
    private var statusBanner: some View {
        switch vm.phase {
        case .idle:
            EmptyView()
        case .resolving:
            banner(icon: nil, tint: Design.cyan, title: "Resolving link…",
                   message: instanceHost.map { "Asking \($0)" } ?? "Asking the instance",
                   actionTitle: "Cancel") { vm.cancel() }
        case .added(let count):
            banner(icon: "checkmark.circle.fill", tint: Design.success,
                   title: "Added \(count) \(count == 1 ? "file" : "files") to the queue",
                   message: "Track progress in the Download Manager.",
                   actionTitle: "View Queue") { dismiss() }
        case .failed(let message):
            banner(icon: "exclamationmark.triangle.fill", tint: Design.danger,
                   title: "Couldn't download", message: message,
                   actionTitle: "Dismiss") { vm.dismissStatus() }
        }
    }

    private func banner(icon: String?, tint: Color, title: String, message: String,
                        actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 13) {
            Rectangle()
                .fill(tint)
                .frame(width: 3)
                .clipShape(Capsule())

            ZStack {
                Circle().fill(tint.opacity(0.18))
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(tint)
                } else {
                    ProgressView().tint(tint).scaleEffect(0.8)
                }
            }
            .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(.caption, design: .rounded).weight(.bold))
                    .foregroundColor(Design.textPrimary)
                Text(message)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(Design.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 6)

            Button(action: action) {
                Text(actionTitle)
                    .font(.system(.caption, design: .rounded).weight(.bold))
                    .foregroundColor(Design.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(13)
        .background(Design.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous)
                .stroke(Design.cardStroke, lineWidth: 1)
        )
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: Download button

    private var downloadButton: some View {
        let busy = vm.phase == .resolving
        return Button(action: submit) {
            HStack(spacing: 8) {
                if busy {
                    ProgressView().tint(.black).scaleEffect(0.85)
                } else {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 16, weight: .bold))
                }
                Text(busy ? "Resolving…" : "Download")
                    .font(Design.display(15, weight: .bold))
            }
            .foregroundColor(.black)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(Design.signatureGradient)
            .clipShape(Capsule())
            .shadow(color: Design.cyan.opacity(0.4), radius: 10, y: 4)
            .opacity(vm.canSubmit ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .disabled(!vm.canSubmit)
        .padding(.horizontal, 20)
        .padding(.top, 18)
    }

    private var footer: some View {
        Text("The link is resolved by your Cobalt instance, then downloaded through the queue in the Download Manager.")
            .font(.system(size: 11))
            .foregroundColor(Design.textTertiary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 40)
            .padding(.top, 16)
    }
}

// MARK: - Picker sheet (multi-file results: carousels, albums, video + audio)

struct CobaltPickerSheet: View {
    let files: [CobaltFile]
    let onConfirm: ([CobaltFile]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<UUID>

    init(files: [CobaltFile], onConfirm: @escaping ([CobaltFile]) -> Void) {
        self.files = files
        self.onConfirm = onConfirm
        _selected = State(initialValue: Set(files.map(\.id)))
    }

    private var chosen: [CobaltFile] { files.filter { selected.contains($0.id) } }

    var body: some View {
        NavigationStack {
            ZStack {
                CobaltBackdrop()

                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(files) { file in row(file) }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
            }
            .navigationTitle("Choose Files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(Design.textPrimary)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(selected.count == files.count ? "None" : "All") {
                        selected = selected.count == files.count ? [] : Set(files.map(\.id))
                    }
                    .foregroundColor(Design.cyan)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    onConfirm(chosen)
                    dismiss()
                } label: {
                    Text(chosen.isEmpty ? "Select files" : "Download \(chosen.count)")
                        .font(Design.display(15, weight: .bold))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(Design.signatureGradient)
                        .clipShape(Capsule())
                        .shadow(color: Design.cyan.opacity(0.4), radius: 10, y: 4)
                        .opacity(chosen.isEmpty ? 0.4 : 1)
                }
                .buttonStyle(.plain)
                .disabled(chosen.isEmpty)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.ultraThinMaterial)
            }
        }
        .preferredColorScheme(.dark)
    }

    private func row(_ file: CobaltFile) -> some View {
        let isOn = selected.contains(file.id)
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            if isOn { selected.remove(file.id) } else { selected.insert(file.id) }
        } label: {
            HStack(spacing: 13) {
                thumbnail(file)

                VStack(alignment: .leading, spacing: 6) {
                    Text(file.filename ?? file.url.lastPathComponent)
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .foregroundColor(Design.textPrimary)
                        .lineLimit(1)

                    HStack(spacing: 4) {
                        Image(systemName: file.kind.icon).font(.system(size: 8, weight: .bold))
                        Text(file.kind.label).font(.system(size: 9, weight: .bold, design: .monospaced))
                    }
                    .foregroundColor(Design.cyan)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Design.cyan.opacity(0.14))
                    .clipShape(Capsule())
                }

                Spacer()

                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(isOn ? AnyShapeStyle(Design.signatureGradient) : AnyShapeStyle(Design.textTertiary))
            }
            .padding(13)
            .background(Design.cardFill)
            .clipShape(RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous)
                    .stroke(isOn ? Design.cyan.opacity(0.5) : Design.cardStroke, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func thumbnail(_ file: CobaltFile) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Design.cardFill)
            if let thumb = file.thumbnail {
                AsyncImage(url: thumb) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        Image(systemName: file.kind.icon)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Design.signatureGradient)
                    }
                }
            } else {
                Image(systemName: file.kind.icon)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Design.signatureGradient)
            }
        }
        .frame(width: 48, height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}
