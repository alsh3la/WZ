//
//  PCRemoteView.swift
//  Menu tab: Remote Control. Your PCs, adding one, and the choices.
//
//  Wire-up: MenuView `.pcRemote`, grim://remote in IncomingURLRouter, and the shortcut "Control my PC".
//

import AppIntents
import SwiftUI
import VisionKit

struct PCRemoteView: View {
    var bottomInset: CGFloat = 0
    /// Opened from outside: go straight to the PC that was used last.
    var openLast = false
    var onClose: (() -> Void)? = nil

    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var remote = PCRemote.shared
    @ObservedObject private var drop = DropSession.shared

    @AppStorage(PCRemoteOption.way) private var way = PCRemoteWay.tailscale.rawValue
    @AppStorage(PCRemoteOption.autoOn) private var autoOn = true
    @AppStorage(PCRemoteOption.autoOff) private var autoOff = false
    @AppStorage(PCRemoteOption.lock) private var lock = false
    @AppStorage(PCRemoteOption.landscape) private var landscape = false
    @AppStorage(PCRemoteOption.awake) private var awake = true
    @AppStorage(PCRemoteOption.touch) private var touch = "mouse"
    @AppStorage(PCRemoteOption.sound) private var sound = true
    @AppStorage(PCRemoteOption.saver) private var saver = false
    @AppStorage(PCRemoteOption.hud) private var hud = false
    @AppStorage(PCRemoteOption.leftHand) private var leftHand = false
    @AppStorage(PCRemoteOption.buttons) private var buttonsRaw = PCRemoteButton.standard

    @State private var address = ""
    @State private var scanning = false
    @State private var renaming: PCRemotePC?
    @State private var newName = ""
    @State private var forgetting: PCRemotePC?
    @State private var startedDrop = false
    @State private var openedLast = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let problem = remote.problem {
                    EdgeStatusRow(icon: "exclamationmark.triangle", color: tokens.colors.accents.amber.foreground, text: problem)
                }
                ForEach(remote.pcs) { pcCard($0) }
                ForEach(newPCs, id: \.self) { newCard($0) }
                ForEach(remote.outdated, id: \.self) { name in
                    EdgeStatusRow(icon: "arrow.down.circle", color: tokens.colors.accents.blue.foreground,
                                  text: "Update Grim on \(name) and it appears here by itself.")
                }
                addCard
                connectingCard
                screenCard
                buttonsCard
            }
            .padding(.horizontal, tokens.spacing.horizontalPadding)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: bottomInset) }
        .menuScreenBackground(image: nil)
        .navigationTitle("Remote Control")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if let onClose { ToolbarItem(placement: .cancellationAction) { Button("Close", action: onClose) } }
        }
        .task {
            LibraryDropView.configureDrop()
            if !drop.isRunning { startedDrop = true; drop.start() }
            if openLast, !openedLast {
                openedLast = true
                await remote.openLast()
            }
            await remote.follow()
        }
        .onDisappear {
            // As it was before, unless something else still needs the connection.
            if startedDrop, remote.visit == nil, !drop.clipboardSync, !drop.transfers.contains(where: { $0.state == .active }) {
                startedDrop = false
                drop.stop()
            }
        }
        .fullScreenCover(item: $remote.visit) { visit in
            PCRemoteScreen(visit: visit) { remote.left(visit) }
        }
        .sheet(isPresented: $scanning) {
            PCRemoteScanner { add($0) }
        }
        .alert("Name", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Save") { if let pc = renaming { remote.rename(pc, to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Forget \(forgetting?.name ?? "")?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                            titleVisibility: .visible, presenting: forgetting) { pc in
            Button("Forget", role: .destructive) { remote.forget(pc) }
        } message: { _ in
            Text("Its address and code are removed from this iPhone. A paired PC comes back by itself while remote control is on there.")
        }
        .animation(.snappy(duration: 0.25), value: remote.pcs)
        .animation(.snappy(duration: 0.25), value: remote.problem)
    }

    private func add(_ text: String) {
        if remote.add(text) {
            address = ""
            remote.problem = nil
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } else {
            remote.problem = "That isn't an address of Grim's Remote page. It looks like https://my-pc.….ts.net:7443 or http://192.168.1.20:7444."
        }
    }

    // MARK: PCs

    private func pcCard(_ pc: PCRemotePC) -> some View {
        let state = remote.state(of: pc)
        let working = remote.busy == pc.id
        let (color, text) = status(pc, state)
        return EdgeCard(pc.name, icon: "desktopcomputer", tint: tokens.colors.accents.blue, subtitle: working ? remote.busyText : text) {
            HStack(spacing: 10) {
                EdgeDot(color: color)
                Menu {
                    Button { newName = pc.name; renaming = pc } label: { Label("Rename", systemImage: "pencil") }
                    if remote.canWake(pc) { Button { remote.wake(pc) } label: { Label("Wake the PC", systemImage: "power") } }
                    if !pc.away.isEmpty {
                        Button { UIPasteboard.general.string = pc.away } label: { Label("Copy address", systemImage: "link") }
                    }
                    Button(role: .destructive) { forgetting = pc } label: { Label("Forget", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).foregroundColor(tokens.colors.textPrimary)
                        .frame(width: 34, height: 34).contentShape(Rectangle())
                }
                .accessibilityLabel("More for \(pc.name)")
            }
        } content: {
            Button { Task { await remote.open(pc) } } label: {
                EdgeActionLabel(working ? remote.busyText : "Open \(pc.name)", icon: "play.fill", busy: working, disabled: remote.busy != nil)
            }
            .buttonStyle(GitHubPressStyle())
            .disabled(remote.busy != nil)
            if let state, state.installed, !(state.on && state.service) {
                Toggle(isOn: Binding(get: { state.on }, set: { on in Task { await remote.turn(on, pc) } })) {
                    label("Remote control on this PC", state.on ? "On. Your devices can open it." : "Off. Nobody can open it.")
                }
                .disabled(remote.busy != nil || state.busy)
            }
            if let name = pc.drop, let refusal = remote.refusals[name] { EdgeCaption(refusal) }
            if let state, state.on, !state.note.isEmpty { EdgeCaption(state.note) }
        }
    }

    private func status(_ pc: PCRemotePC, _ state: PCRemoteState?) -> (Color, String) {
        let c = tokens.colors
        switch remote.reach[pc.id] ?? .looking {
        case .away: return (c.accents.teal.foreground, "Ready, through Tailscale")
        case .home: return (c.accents.teal.foreground, "Ready, on your Wi-Fi")
        case .looking: return (c.textSecondary, "Looking for it…")
        case .none:
            if let state { return (c.accents.amber.foreground, state.on ? "On, but not reachable from here yet" : "Connected, remote control is off") }
            return (c.textSecondary, "Not reachable right now")
        }
    }

    /// Paired PCs that haven't told an address yet: remote control is off there, or not set up.
    private var newPCs: [String] {
        remote.askable.filter { name in !remote.pcs.contains { $0.drop == name } }
    }

    private func newCard(_ name: String) -> some View {
        let state = remote.states[name]
        return EdgeCard(name, icon: "desktopcomputer", tint: tokens.colors.accents.blue, subtitle: "Connected to Grim") {
            if let refusal = remote.refusals[name] {
                EdgeCaption(refusal)
            } else if let state, !state.installed {
                EdgeCaption("Remote control isn't set up on this PC yet. In Grim on the PC, open Remote and press the button there once.")
            } else if let state, state.on {
                EdgeCaption(state.note.isEmpty ? "It's on, but has no address yet." : state.note)
            } else {
                Button { Task { await remote.turnOnNew(name) } } label: {
                    EdgeActionLabel(remote.busy == nil ? "Turn on remote control" : remote.busyText, icon: "power",
                                    busy: remote.busy != nil || state == nil, disabled: remote.busy != nil)
                }
                .buttonStyle(GitHubPressStyle())
                .disabled(remote.busy != nil || state == nil)
            }
        }
    }

    // MARK: Adding

    private var addCard: some View {
        EdgeCard("Add a PC", icon: "plus", tint: tokens.colors.accents.teal, subtitle: "With the code on Grim's Remote page") {
            if remote.pcs.isEmpty {
                EdgeCaption("On the PC, open Grim, Remote, and turn it on. If this iPhone is paired in Mac Drop, the PC appears here by itself. Otherwise scan its code.")
            }
            Button { scanning = true } label: { EdgeActionLabel("Scan the code", icon: "qrcode.viewfinder", kind: .secondary) }
                .buttonStyle(GitHubPressStyle())
            EdgeField(label: "Or its address", icon: "link", text: $address, placeholder: "https://my-pc.….ts.net:7443", keyboard: .URL) { add(address) }
            if !address.isEmpty {
                Button { add(address) } label: { EdgeActionLabel("Add", icon: "plus") }.buttonStyle(GitHubPressStyle())
            }
        }
    }

    // MARK: Choices

    private var connectingCard: some View {
        EdgeCard("Connecting", icon: "point.3.connected.trianglepath.dotted", tint: tokens.colors.accents.purple) {
            Picker(selection: $way) {
                ForEach(PCRemoteWay.allCases) { Text($0.title).tag($0.rawValue) }
            } label: { label("Way in", "Tailscale is encrypted and works everywhere.") }
                .pickerStyle(.navigationLink)
            option("Turn it on when I open the PC", "At home, when Grim on the PC is connected.", $autoOn)
            option("Turn it off when I leave", "Only when opening turned it on.", $autoOff)
            option("Ask for Face ID", "Before the PC's screen is shown.", $lock)
        }
    }

    private var screenCard: some View {
        EdgeCard("On the screen", icon: "iphone.gen3", tint: tokens.colors.accents.amber, subtitle: "How each visit starts") {
            VStack(alignment: .leading, spacing: 8) {
                label("My finger", touch == "direct" ? "Taps where you touch." : "Moves the mouse, like a trackpad.")
                Picker("My finger", selection: $touch) {
                    Text("Moves the mouse").tag("mouse")
                    Text("Taps directly").tag("direct")
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            option("Sideways", "Turns the picture to landscape by itself.", $landscape)
            option("Sound", "Plays the PC's sound on the iPhone.", $sound)
            option("Use less data", "A simpler picture, for mobile data.", $saver)
            option("Show connection details", "Speed and delay, in a corner.", $hud)
            option("Keep the iPhone awake", "While the PC's screen is open.", $awake)
        }
    }

    private var buttonsCard: some View {
        EdgeCard("Shortcut buttons", icon: "square.grid.2x2", tint: tokens.colors.accents.coral,
                 subtitle: "\(PCRemoteButton.chosen(buttonsRaw).count) of \(PCRemoteButton.all.count) shown") {
            NavigationLink { PCRemoteButtonsView(bottomInset: bottomInset) } label: {
                EdgeActionLabel("Choose and arrange", icon: "slider.horizontal.3", kind: .secondary)
            }
            .buttonStyle(GitHubPressStyle())
            option("On the left side", "For the left hand.", $leftHand)
        }
    }

    private func option(_ title: String, _ about: String, _ value: Binding<Bool>) -> some View {
        Toggle(isOn: value) { label(title, about) }
    }

    private func label(_ title: String, _ about: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
            EdgeCaption(about)
        }
        .multilineTextAlignment(.leading)
    }
}

// MARK: - Which buttons

private struct PCRemoteButtonsView: View {
    var bottomInset: CGFloat = 0
    @AppStorage(PCRemoteOption.buttons) private var raw = PCRemoteButton.standard

    private var shown: [PCRemoteButton] { PCRemoteButton.chosen(raw) }
    private var others: [PCRemoteButton] { PCRemoteButton.all.filter { !shown.contains($0) } }

    var body: some View {
        List {
            Section {
                ForEach(shown) { Label($0.title, systemImage: $0.icon) }
                    .onMove { from, to in
                        var next = shown
                        next.move(fromOffsets: from, toOffset: to)
                        save(next)
                    }
                    .onDelete { at in
                        var next = shown
                        next.remove(atOffsets: at)
                        save(next)
                    }
            } header: { Text("Shown") } footer: { Text("Drag to arrange them.") }
            Section("More") {
                ForEach(others) { button in
                    Button { save(shown + [button]) } label: {
                        HStack {
                            Label(button.title, systemImage: button.icon)
                            Spacer()
                            Image(systemName: "plus.circle.fill").foregroundStyle(.green)
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
            Section { Button("Back to the usual ones") { withAnimation { raw = PCRemoteButton.standard } } } footer: {
                Text("Ctrl Alt Del only works while “Reach the locked PC” is on in Grim on the PC.")
            }
        }
        .environment(\.editMode, .constant(.active))
        .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: bottomInset) }
        .navigationTitle("Shortcut buttons")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func save(_ buttons: [PCRemoteButton]) {
        withAnimation { raw = buttons.map(\.id).joined(separator: ",") }
    }
}

// MARK: - Scanner

private struct PCRemoteScanner: View {
    let onScan: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    PCRemoteCamera { text in
                        onScan(text)
                        dismiss()
                    }
                    .ignoresSafeArea(edges: .bottom)
                } else {
                    ContentUnavailableView("The camera isn't available", systemImage: "camera",
                                           description: Text("Allow it for Grim in Settings, or type the address instead."))
                }
            }
            .navigationTitle("Scan the code on the PC")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}

private struct PCRemoteCamera: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let camera = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        camera.delegate = context.coordinator
        DispatchQueue.main.async { try? camera.startScanning() }
        return camera
    }

    func updateUIViewController(_ camera: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ camera: DataScannerViewController, coordinator: Coordinator) { camera.stopScanning() }
    func makeCoordinator() -> Coordinator { Coordinator(onScan: onScan) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onScan: (String) -> Void
        private var done = false
        init(onScan: @escaping (String) -> Void) { self.onScan = onScan }

        func dataScanner(_ camera: DataScannerViewController, didAdd added: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in added {
                // Other codes in the picture are passed over.
                if case .barcode(let code) = item, let text = code.payloadStringValue, PCRemoteAddress(text) != nil {
                    done = true
                    camera.stopScanning()
                    onScan(text)
                    return
                }
            }
        }
    }
}

// MARK: - Shortcuts

/// Shortcuts › "Control my PC": opens the PC that was used last. Also for the Action button and Back Tap.
nonisolated struct OpenPCRemoteIntent: AppIntent {
    static var title: LocalizedStringResource { "Control my PC" }
    static var description: IntentDescription { IntentDescription("Opens your PC's screen in Grim, the one you used last.") }
    static var openAppWhenRun: Bool { true }

    init() {}

    func perform() async throws -> some IntentResult {
        await MainActor.run { IncomingURLRouter.shared.pcRemote = true }
        return .result()
    }
}
