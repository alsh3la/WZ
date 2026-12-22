//
//  LibraryDropView.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//
//  Library tab: "Mac Drop". One device at a time, drawn as a monitor: live status while it's on, Connect or Wake
//  while it isn't. Below it: PC tools, sending, transfers and options.
//  Uses DropSession (DropTransfer.swift). Received files land in Documents/Mac Drop.
//

import SwiftUI
import UniformTypeIdentifiers
import QuickLook

struct LibraryDropView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var drop = DropSession.shared
    @ObservedObject private var keepAlive = DropKeepAlive.shared
    @ObservedObject private var mic = DropMic.shared

    @State private var picked: String?              // device chosen in the switcher (nil = the best one)
    @State private var notice: Notice?
    @State private var showPower = false
    @State private var showAudio = false
    @State private var waking: String?
    @State private var pendingPower: PendingPower?
    @State private var shotBusy = false
    @State private var boostBusy = false
    @State private var browsing: PCRef?
    @State private var targeted = false
    @State private var showImporter = false
    @State private var showLocalPicker = false
    @State private var showTips = false
    @State private var errorText: String?

    private struct PCRef: Identifiable { let id: String }

    private struct PendingPower: Identifiable {
        let action: DropPowerAction
        let pc: String
        var id: String { pc + action.rawValue }
    }

    /// A short message on the monitor. `cancelOn` adds a Cancel button (shutdown and restart wait 10 s on the PC).
    private struct Notice: Equatable {
        let id = UUID()
        let text: String
        var isError = false
        var cancelOn: String?
    }

    private enum DeviceState { case connected, connecting, waking, nearby, offline }

    /// Where Drop saves files and what happens after one arrives. Called at launch and when this view opens.
    static func configureDrop() {
        let drop = DropSession.shared
        drop.receiveDirectory = inbox
        drop.onFileReceived = { url in
            NotificationCenter.default.post(name: Notification.Name("FileDownloaded"), object: nil)
            // Thunder "On Import" rules
            ThunderEventBus.shared.post(.imported([url], into: url.deletingLastPathComponent()))
        }
    }

    /// Documents/Mac Drop (created on demand).
    static var inbox: URL {
        let d = LibraryStore.documents.appendingPathComponent("Mac Drop", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    // MARK: Devices

    /// Everything nearby or connected, plus PCs that can be woken.
    private var devices: [String] {
        Set(drop.nearby.map(\.displayName))
            .union(drop.connected.map(\.displayName))
            .union(drop.wakeInfo.keys)
            .sorted()
    }

    private var device: String? {
        let all = devices
        if let picked, all.contains(picked) { return picked }
        let connected = drop.connected.map(\.displayName)
        return connected.first(where: drop.isPC) ?? connected.first
            ?? drop.connecting.first?.displayName
            ?? all.first { drop.wakeInfo[$0] != nil } ?? all.first
    }

    private func state(of name: String) -> DeviceState {
        let peer = DropPeer(displayName: name)
        if drop.connected.contains(peer) { return .connected }
        if waking == name { return .waking }
        if drop.connecting.contains(peer) { return .connecting }
        return drop.nearby.contains(peer) ? .nearby : .offline
    }

    /// Where files go: the device on screen, when it's connected.
    private var target: DropPeer? {
        guard let device else { return nil }
        return drop.connected.first { $0.displayName == device }
    }

    // MARK: Body

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 40)
            }
            .libraryBackground()
            .toolbar(.hidden, for: .navigationBar)
            .dropDestination(for: URL.self) { urls, _ in
                send(urls, scoped: true)
                return true
            } isTargeted: { targeted = $0 }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.item, .folder],
                          allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                send(urls, scoped: true)
            }
            .sheet(isPresented: $showLocalPicker) {
                DriveLocalPicker { urls in send(urls, scoped: false) }
            }
            .sheet(item: $browsing) { pc in
                PCFilesBrowser(pc: pc.id)
            }
            .sheet(item: $drop.lastScreenshot) { shot in
                PCScreenshotView(shot: shot)
            }
            .alert("Drop", isPresented: Binding(get: { errorText != nil },
                                                set: { if !$0 { errorText = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorText ?? "") }
            .modifier(DropPairingAlert())
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
        .onAppear {
            Self.configureDrop()
            drop.start()
            if !drop.wakeInfo.isEmpty { DropNotifier.requestPermission() }
        }
        .onDisappear {
            // Keep listening while a transfer is running, or while clipboard sync is on.
            if !drop.clipboardSync && !drop.transfers.contains(where: { $0.state == .active }) { drop.stop() }
        }
        .onChange(of: drop.connected) { _, now in
            if let waking, now.contains(DropPeer(displayName: waking)) { self.waking = nil }
            if target == nil { showPower = false }
        }
        .onChange(of: drop.nearby) { old, now in
            // The PC is back on the network: from here it's a normal connection.
            guard let waking else { return }
            let peer = DropPeer(displayName: waking)
            if now.contains(peer) && !old.contains(peer) { self.waking = nil }
        }
        .task(id: waking) {
            guard let name = waking else { return }
            do { try await Task.sleep(for: .seconds(90)) } catch { return }
            waking = nil
            say("\(name) didn't answer. Check Wake-on-LAN in Setup tips below.", isError: true)
        }
        .task(id: notice?.id) {
            guard notice != nil else { return }
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            notice = nil
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 26) {
            header

            VStack(spacing: 18) {
                if devices.count > 1 { switcher }
                monitor
                if let device, state(of: device) == .connected { tools(device) }
            }

            if let e = drop.lastError { errorRow(e) }

            sendSection
            if !drop.transfers.isEmpty { transfersSection }
            optionsCard
            tips
        }
        .animation(.smooth(duration: 0.25), value: drop.connected)
        .animation(.smooth(duration: 0.25), value: showPower)
        .animation(.smooth(duration: 0.25), value: showAudio)
    }

    private var header: some View {
        HStack {
            Text("Mac Drop")
                .font(.system(size: 32, weight: .heavy)).foregroundColor(.white)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button { dismiss() } label: {
                Text("Done").font(.system(size: 17, weight: .semibold)).foregroundColor(LibraryTheme.accentSoft)
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 18, weight: .semibold)).foregroundColor(.white).lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }

    /// Only with more than one device.
    private var switcher: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(devices, id: \.self) { name in
                    let selected = name == device
                    Button {
                        picked = name
                        showPower = false
                        showAudio = false
                    } label: {
                        HStack(spacing: 7) {
                            Circle().fill(dotColor(state(of: name))).frame(width: 7, height: 7)
                            Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        }
                        .foregroundColor(selected ? .white : LibraryTheme.secondary)
                        .padding(.horizontal, 14).frame(height: 44)
                        .background(Capsule().fill(selected ? LibraryTheme.tile : LibraryTheme.card))
                    }
                    .buttonStyle(DropPressStyle())
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private func errorRow(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 13)).foregroundColor(LibraryTheme.danger)
            Spacer(minLength: 0)
            Button { drop.lastError = nil } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundColor(LibraryTheme.secondary)
                    .frame(width: 44, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
    }

    // MARK: Monitor

    private var monitor: some View {
        let on = device.map { state(of: $0) == .connected } ?? false
        return VStack(spacing: 0) {
            screen
                .padding(.horizontal, 18).padding(.vertical, 16)
                .frame(maxWidth: .infinity, minHeight: 236, alignment: .topLeading)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
                    shape.fill(LibraryTheme.card)
                        .overlay(shape.fill(LibraryTheme.tile.opacity(on ? 0.65 : 0)))
                        .overlay(shape.strokeBorder(on ? LibraryTheme.accent.opacity(0.45) : Color.white.opacity(0.1),
                                                    lineWidth: 1.5))
                }
                .contextMenu { monitorMenu }
            Rectangle().fill(Color.white.opacity(0.07)).frame(width: 54, height: 14).accessibilityHidden(true)
            Capsule().fill(Color.white.opacity(0.14)).frame(width: 128, height: 5).accessibilityHidden(true)
        }
    }

    @ViewBuilder private var monitorMenu: some View {
        if let device {
            if state(of: device) == .connected && drop.supports("power", on: device) {
                Button("Cancel Shutdown", systemImage: "xmark.circle") { runPower(.cancel, on: device) }
            }
            if drop.wakeInfo[device] != nil {
                Button("Forget Network Address", systemImage: "trash", role: .destructive) { drop.forgetWakeInfo(device) }
            }
        }
    }

    @ViewBuilder private var screen: some View {
        if let device {
            let now = state(of: device)
            VStack(alignment: .leading, spacing: 14) {
                screenHeader(device, now)
                Spacer(minLength: 0)
                switch now {
                case .connected:
                    if showPower { powerPanel(device) }
                    else if drop.supports("stats", on: device) && drop.isPC(device) { PCStatsView(name: device) }
                    else {
                        Text("Ready for files and clipboard text.")
                            .font(.system(size: 15)).foregroundColor(.white.opacity(0.7))
                    }
                case .connecting:
                    screenText("Waiting for \(device) to answer.")
                    if drop.wakeInfo[device] != nil { wakeButton(device, prominent: false) }
                case .waking:
                    screenText("Wake signal sent. It can take 10 to 30 seconds to start.")
                    wakeButton(device, title: "Send Again", prominent: false)
                case .nearby:
                    HStack(spacing: 10) {
                        screenButton("Connect", "link", prominent: true) { drop.invite(DropPeer(displayName: device)) }
                        if drop.wakeInfo[device] != nil { wakeButton(device, prominent: false) }
                    }
                case .offline:
                    screenText("Asleep or off, or not on this Wi-Fi.")
                    wakeButton(device, prominent: true)
                }
                Spacer(minLength: 0)
                if let notice { noticeRow(notice) }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Looking for your devices").font(.system(size: 20, weight: .bold)).foregroundColor(.white)
                }
                screenText("Open Grim on your PC or Grim Finder on your Mac, on the same Wi-Fi. After the first connection, Grim can also wake your PC from here.")
            }
        }
    }

    private func screenText(_ text: String) -> some View {
        Text(text).font(.system(size: 14)).foregroundColor(.white.opacity(0.7))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func screenHeader(_ name: String, _ state: DeviceState) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(size: 23, weight: .bold)).foregroundColor(.white).lineLimit(1)
                HStack(spacing: 7) {
                    if state == .connecting || state == .waking { ProgressView().controlSize(.mini) }
                    else { Circle().fill(dotColor(state)).frame(width: 8, height: 8) }
                    Text(label(state)).font(.system(size: 14)).foregroundColor(.white.opacity(0.7))
                }
            }
            .accessibilityElement(children: .combine)
            Spacer()
            if state == .connected && drop.isPC(name) && drop.supports("power", on: name) {
                Button { showPower.toggle() } label: {
                    Image(systemName: showPower ? "xmark" : "power")
                        .font(.system(size: 17, weight: .semibold)).foregroundColor(.white)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(LibraryTheme.accent.opacity(0.3)))
                }
                .buttonStyle(DropPressStyle())
                .accessibilityLabel(showPower ? "Close power options" : "Power options")
            }
        }
    }

    private func label(_ state: DeviceState) -> String {
        switch state {
        case .connected: "Connected"
        case .connecting: "Connecting"
        case .waking: "Waking up"
        case .nearby: "Nearby, not connected"
        case .offline: "Offline or asleep"
        }
    }

    private func dotColor(_ state: DeviceState) -> Color {
        switch state {
        case .connected: Color(hex: 0x63D297)
        case .connecting, .waking: .orange
        case .nearby: LibraryTheme.accentSoft
        case .offline: LibraryTheme.secondary
        }
    }

    private func screenButton(_ title: String, _ symbol: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 16, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                .frame(maxWidth: .infinity).frame(height: 50)
                .background(Capsule().fill(prominent ? LibraryTheme.accent : Color.white.opacity(0.1)))
        }
        .buttonStyle(DropPressStyle())
    }

    private func wakeButton(_ name: String, title: String? = nil, prominent: Bool) -> some View {
        screenButton(title ?? "Wake", "bolt.fill", prominent: prominent) { wakePC(name) }
    }

    private func noticeRow(_ notice: Notice) -> some View {
        HStack(alignment: .center, spacing: 8) {
            if notice.isError {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundColor(.orange)
            }
            Text(notice.text).font(.system(size: 13)).foregroundColor(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let pc = notice.cancelOn {
                Button { runPower(.cancel, on: pc) } label: {
                    Text("Cancel").font(.system(size: 14, weight: .semibold)).foregroundColor(.white)
                        .padding(.horizontal, 16).frame(height: 44)
                        .background(Capsule().fill(LibraryTheme.danger))
                }
                .buttonStyle(DropPressStyle())
            }
        }
    }

    // MARK: Power

    private func powerPanel(_ name: String) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
            ForEach([DropPowerAction.lock, .sleep, .restart, .shutdown], id: \.self) { action in
                Button {
                    if action == .shutdown || action == .restart { pendingPower = PendingPower(action: action, pc: name) }
                    else { runPower(action, on: name) }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: action.symbol).font(.system(size: 17, weight: .semibold)).frame(width: 22)
                        Text(action.title).font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 14).frame(height: 54)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(action == .shutdown ? LibraryTheme.danger.opacity(0.45) : LibraryTheme.accent.opacity(0.28)))
                }
                .buttonStyle(DropPressStyle())
            }
        }
        .confirmationDialog(pendingPower.map { "\($0.action.title) \($0.pc)?" } ?? "",
                            isPresented: Binding(get: { pendingPower != nil }, set: { if !$0 { pendingPower = nil } }),
                            titleVisibility: .visible,
                            presenting: pendingPower) { p in
            Button(p.action.title, role: .destructive) { runPower(p.action, on: p.pc) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The PC waits 10 seconds first. Open programs may lose unsaved work.")
        }
    }

    private func say(_ text: String, isError: Bool = false, cancelOn: String? = nil) {
        notice = Notice(text: text, isError: isError, cancelOn: cancelOn)
    }

    private func runPower(_ action: DropPowerAction, on name: String) {
        Task { @MainActor in
            do {
                try await drop.sendPower(action, to: name)
                showPower = false
                switch action {
                case .shutdown: say("Shutting down in 10 seconds.", cancelOn: name)
                case .restart: say("Restarting in 10 seconds.", cancelOn: name)
                case .cancel: say("Shutdown cancelled.")
                default: say("\(action.title): sent to \(name).")
                }
            } catch {
                say(error.localizedDescription, isError: true)
            }
        }
    }

    private func wakePC(_ name: String) {
        do {
            try drop.wake(name)
            notice = nil
            waking = name
        } catch {
            say(error.localizedDescription, isError: true)
        }
    }

    // MARK: PC tools

    @ViewBuilder private func tools(_ name: String) -> some View {
        if drop.isPC(name) {
            let hasAudio = drop.supports("power", on: name) || drop.micAvailable(on: name)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if drop.supports("shot", on: name) {
                        Button { takeScreenshot(name) } label: { tool("Screenshot", "camera.viewfinder", busy: shotBusy) }
                            .disabled(shotBusy)
                    }
                    if drop.supports("list", on: name) {
                        Button { browsing = PCRef(id: name) } label: { tool("PC Files", "folder") }
                    }
                    if drop.supports("boost", on: name) {
                        Menu {
                            Button("Game Boost", systemImage: "bolt.fill") { runBoost("boost", on: name) }
                            Button("Reopen Apps", systemImage: "arrow.uturn.backward") { runBoost("reopen", on: name) }
                        } label: { tool("Boost", "gauge.with.dots.needle.67percent", busy: boostBusy) }
                            .disabled(boostBusy)
                    }
                    if hasAudio {
                        Button { showAudio.toggle() } label: {
                            tool("Audio", "waveform", active: showAudio || mic.isLive(on: name))
                        }
                    }
                }
                .buttonStyle(DropPressStyle())

                if hasAudio && (showAudio || mic.isLive(on: name)) { audioCard(name) }

                if !["power", "stats", "list", "shot", "boost"].allSatisfy({ drop.supports($0, on: name) }) {
                    Text("Update Grim on \(name) for more controls here.")
                        .font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
                }
            }
        }
    }

    private func tool(_ title: String, _ symbol: String, busy: Bool = false, active: Bool = false) -> some View {
        VStack(spacing: 7) {
            Group {
                if busy { ProgressView().controlSize(.small) }
                else { Image(systemName: symbol).font(.system(size: 20, weight: .medium)) }
            }
            .frame(height: 24)
            Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundColor(active ? .white : LibraryTheme.accentSoft)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity).frame(height: 72)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(active ? LibraryTheme.accent : LibraryTheme.card))
        .contentShape(Rectangle())
    }

    /// iPhone as the PC's microphone (DropMic.swift), and the PC as this iPhone's Bluetooth speaker (experimental).
    private func audioCard(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if drop.micAvailable(on: name) { DropMicRow(pc: name) }
            if drop.supports("power", on: name) {
                if drop.micAvailable(on: name) { Divider().overlay(Color.white.opacity(0.08)) }
                HStack(spacing: 8) {
                    ForEach([DropPowerAction.speaker, .speakerOff], id: \.self) { action in
                        Button { runPower(action, on: name) } label: {
                            Label(action == .speaker ? "Play iPhone Audio on PC" : "Stop", systemImage: action.symbol)
                                .font(.system(size: 14, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                .frame(maxWidth: action == .speaker ? .infinity : nil).padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered).tint(LibraryTheme.accent)
                    }
                }
                Text("Experimental. Pair the iPhone with Windows Bluetooth once.")
                    .font(.system(size: 12)).foregroundColor(LibraryTheme.secondary)
            }
        }
        .padding(16)
        .libraryCard()
    }

    private func runBoost(_ action: String, on name: String) {
        boostBusy = true
        Task { @MainActor in
            defer { boostBusy = false }
            do { say(try await drop.gameBoost(action, on: name)) }
            catch { say(error.localizedDescription, isError: true) }
        }
    }

    private func takeScreenshot(_ name: String) {
        shotBusy = true
        Task { @MainActor in
            defer { shotBusy = false }
            do { try await drop.requestScreenshot(from: name) }
            catch { say(error.localizedDescription, isError: true) }
        }
    }

    // MARK: Send

    private var sendSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                sectionTitle(target.map { "Send to \($0.displayName)" } ?? "Send")
                Spacer()
                if target == nil {
                    Text("Connect first").font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
                }
            }
            HStack(spacing: 8) {
                sendTile("Files", "doc.badge.arrow.up") { showImporter = true }
                sendTile("Library", "square.grid.2x2") { showLocalPicker = true }
            }
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LibraryTheme.accent)
                        .overlay(Label("Drop to send", systemImage: "arrow.down.doc.fill")
                            .font(.system(size: 17, weight: .semibold)).foregroundColor(.white))
                        .allowsHitTesting(false)
                }
            }
            clipboardCard
        }
        .animation(.easeOut(duration: 0.15), value: targeted)
    }

    private func sendTile(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        let ready = target != nil
        return Button(action: action) {
            VStack(alignment: .leading) {
                Image(systemName: symbol).font(.system(size: 22, weight: .medium))
                Spacer(minLength: 0)
                Text(title).font(.system(size: 16, weight: .semibold))
            }
            .foregroundColor(ready ? .white : LibraryTheme.secondary)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading).frame(height: 84)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(ready ? LibraryTheme.accent : LibraryTheme.card))
        }
        .buttonStyle(DropPressStyle())
        .disabled(!ready)
    }

    /// The system Paste button, so iOS doesn't ask for permission on every tap.
    private var clipboardCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text("Clipboard text").font(.system(size: 16, weight: .medium))
                    .foregroundColor(drop.connected.isEmpty ? LibraryTheme.secondary : .white)
                Spacer()
                PasteButton(payloadType: String.self) { strings in
                    guard let text = strings.first, !text.isEmpty else { return }
                    Task { @MainActor in
                        let names = await drop.sendClipboard(text)
                        if names.isEmpty { say("The clipboard text wasn't delivered.", isError: true) }
                        else { say("Clipboard sent to \(names.joined(separator: ", ")).") }
                    }
                }
                .buttonBorderShape(.capsule)
                .tint(LibraryTheme.accent)
                .disabled(drop.connected.isEmpty)
            }
            if let clip = drop.lastClip {
                Divider().overlay(Color.white.opacity(0.08))
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        (Text("From \(clip.from), ") + Text(clip.date, style: .relative) + Text(" ago"))
                            .font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
                        Text(clip.text).font(.system(size: 15)).foregroundColor(.white).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    Button { UIPasteboard.general.string = clip.text } label: {
                        Text("Copy").font(.system(size: 15, weight: .semibold)).foregroundColor(LibraryTheme.accentSoft)
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .libraryCard(corner: 18)
    }

    // MARK: Transfers

    private var transfersSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                sectionTitle("Transfers")
                Spacer()
                if drop.transfers.contains(where: { $0.state != .active }) {
                    Button { withAnimation { drop.clearFinished() } } label: {
                        Text("Clear finished").font(.system(size: 15)).foregroundColor(LibraryTheme.accentSoft)
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            ForEach(drop.transfers) { transferRow($0) }
        }
    }

    private func transferRow(_ t: DropTransfer) -> some View {
        HStack(spacing: 12) {
            Image(systemName: transferSymbol(t))
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(transferColor(t))
                .frame(width: 40, height: 40)
                .background(LibraryTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 12) {
                    Text(t.name).font(.system(size: 15, weight: .medium)).foregroundColor(.white)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if t.state == .active {
                        Text("\(Int((t.fraction * 100).rounded()))%")
                            .font(.system(size: 14).monospacedDigit()).foregroundColor(LibraryTheme.secondary)
                    }
                }
                switch t.state {
                case .active:
                    ProgressView(value: min(max(t.fraction, 0), 1)).tint(LibraryTheme.accentSoft)
                case .done:
                    Text(t.direction == .sending ? "Sent to \(t.peer)" : "Received from \(t.peer)")
                        .font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
                case .failed(let message):
                    Text(message).font(.system(size: 13)).foregroundColor(LibraryTheme.danger).lineLimit(2)
                }
            }
        }
        .frame(minHeight: 56)
        .accessibilityElement(children: .combine)
    }

    private func transferSymbol(_ t: DropTransfer) -> String {
        switch t.state {
        case .active: t.direction == .sending ? "arrow.up" : "arrow.down"
        case .done: "checkmark"
        case .failed: "exclamationmark"
        }
    }

    private func transferColor(_ t: DropTransfer) -> Color {
        switch t.state {
        case .active: LibraryTheme.accentSoft
        case .done: Color(hex: 0x63D297)
        case .failed: LibraryTheme.danger
        }
    }

    // MARK: Options

    private var optionsCard: some View {
        VStack(spacing: 0) {
            option("Clipboard sync", "Text copied on the PC lands here while Grim is open", $drop.clipboardSync)
            Divider().overlay(Color.white.opacity(0.08))
            option("Let my PC browse Library", "Paired devices only, while Grim is open", $drop.allowFileBrowsing)
            Divider().overlay(Color.white.opacity(0.08))
            option("Keep running in background", keepAliveText, $keepAlive.enabled)
        }
        .padding(.horizontal, 16).padding(.vertical, 4)
        .libraryCard()
    }

    private var keepAliveText: String {
        guard keepAlive.enabled else { return "Experimental. Stays connected and shows calls on the PC. Uses more battery" }
        return keepAlive.running ? "Running until you turn this off or swipe Grim away"
                                 : "Paused by a call or another app's audio. Restarts by itself"
    }

    private func option(_ title: String, _ detail: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16, weight: .medium)).foregroundColor(.white)
                Text(detail).font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(LibraryTheme.accent)
        .padding(.vertical, 12)
    }

    // MARK: Setup tips

    private var tips: some View {
        DisclosureGroup(isExpanded: $showTips) {
            VStack(alignment: .leading, spacing: 12) {
                tip("PC controls", "In Grim on the PC, open Settings › Devices & access and turn on power control, screenshots and files. Pair with “Always Allow”.")
                tip("Wake", "Turn on Wake-on-LAN in the BIOS and in the network adapter. Connect once while the PC is on, so Grim learns its address.")
                tip("Shortcuts", "Use “Wake PC”, “PC Power” and “Send Clipboard to PC”. Set one in Settings › Accessibility › Touch › Back Tap to run it from anywhere.")
                tip("Received files", "They're saved in Library › Mac Drop.")
            }
            .padding(.top, 10)
        } label: {
            Text("Setup tips").font(.system(size: 15, weight: .medium)).foregroundColor(LibraryTheme.secondary)
                .frame(minHeight: 44)
        }
        .tint(LibraryTheme.secondary)
        .padding(.horizontal, 4)
    }

    private func tip(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundColor(.white)
            Text(text).font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Sending

    /// Files go as they are; folders are zipped first (LibraryZip) and the temp zip is removed afterwards.
    private func send(_ urls: [URL], scoped: Bool) {
        guard let target else {
            errorText = "\(device ?? "Your device") isn't connected. Open Grim on it and wait for “Connected”."
            return
        }
        let peers = [target]
        for url in urls {
            let access = scoped && url.startAccessingSecurityScopedResource()
            let release: @MainActor () -> Void = { if access { url.stopAccessingSecurityScopedResource() } }
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false

            if isDir {
                let tmpDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("Drop-\(UUID().uuidString)", isDirectory: true)
                let zipURL = tmpDir.appendingPathComponent(url.lastPathComponent + ".zip")
                Task {
                    do {
                        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
                        try await Task.detached { try LibraryZip.zip(items: [url], to: zipURL) }.value
                        drop.send(zipURL, to: peers) {
                            try? FileManager.default.removeItem(at: tmpDir)
                            release()
                        }
                    } catch {
                        try? FileManager.default.removeItem(at: tmpDir)
                        release()
                        errorText = error.localizedDescription
                    }
                }
            } else {
                drop.send(url, to: peers, cleanup: release)
            }
        }
    }
}

/// Presses feel the same on every custom button in Mac Drop.
private struct DropPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.65 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The pairing question with the 6-digit code.
private struct DropPairingAlert: ViewModifier {
    @ObservedObject private var drop = DropSession.shared

    func body(content: Content) -> some View {
        content
            .alert("Pair with “\(drop.pendingInvite?.peer.displayName ?? "device")”?",
                   isPresented: Binding(get: { drop.pendingInvite != nil }, set: { _ in })) {
                Button("Always Allow") { answer(accept: true, remember: true) }
                Button("Allow Once") { answer(accept: true, remember: false) }
                Button("Decline", role: .cancel) { answer(accept: false, remember: false) }
            } message: {
                Text("Check that “\(drop.pendingInvite?.peer.displayName ?? "the other device")” shows the same code:\n\n\(drop.pendingInvite?.code ?? "")\n\nIf the codes don't match, decline.")
            }
    }

    private func answer(accept: Bool, remember: Bool) {
        if let invite = drop.pendingInvite { drop.respond(invite, accept: accept, remember: remember) }
    }
}

// MARK: - PC monitoring

/// CPU / GPU / RAM / temperature of a connected PC, refreshed every 3 s while visible.
private struct PCStatsView: View {
    let name: String
    @ObservedObject private var drop = DropSession.shared
    @State private var error: String?

    private struct Metric: Identifiable {
        let id: String
        let value: String
        let unit: String
        let fraction: Double
        var tint: Color = LibraryTheme.accentSoft
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let s = drop.pcStats[name] {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(metrics(s)) { column($0) }
                }
                VStack(alignment: .leading, spacing: 3) {
                    let line = detail(s)
                    if !line.isEmpty { Text(line) }
                    if let up = s.uptime { Text("On for \(uptime(up))") }
                }
                .font(.system(size: 13).monospacedDigit())
                .foregroundColor(.white.opacity(0.7))
                .lineLimit(1).minimumScaleFactor(0.75)
            } else if let error {
                Text(error).font(.system(size: 14)).foregroundColor(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading status").font(.system(size: 14)).foregroundColor(.white.opacity(0.7))
                }
            }
        }
        .task(id: name) {
            while !Task.isCancelled {
                do {
                    try await drop.refreshStats(from: name)
                    error = nil
                } catch {
                    self.error = error.localizedDescription
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func column(_ m: Metric) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(m.id).font(.system(size: 13)).foregroundColor(.white.opacity(0.7))
            (Text(m.value).font(.system(size: 25, weight: .semibold).monospacedDigit()).foregroundColor(.white)
                + Text(m.unit).font(.system(size: 13, weight: .medium)).foregroundColor(.white.opacity(0.7)))
            ProgressView(value: min(max(m.fraction, 0), 1)).tint(m.tint)
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Only what the PC reports (no NVIDIA GPU → no GPU columns).
    private func metrics(_ s: DropPCStats) -> [Metric] {
        var out: [Metric] = []
        if let cpu = s.cpu { out.append(Metric(id: "CPU", value: "\(Int(cpu.rounded()))", unit: "%", fraction: cpu / 100)) }
        if let gpu = s.gpu { out.append(Metric(id: "GPU", value: "\(Int(gpu.rounded()))", unit: "%", fraction: gpu / 100)) }
        if let used = s.ram, let total = s.ramTotal, total > 0 {
            out.append(Metric(id: "RAM", value: gb(used), unit: " GB", fraction: Double(used) / Double(total)))
        }
        if let temp = s.gpuTemp {
            out.append(Metric(id: "GPU temp", value: "\(Int(temp.rounded()))", unit: "°C", fraction: temp / 100, tint: tempColor(temp)))
        }
        return out
    }

    /// "RTX 3060 · 120 W · Fan 45% · VRAM 8.2/12 GB"
    private func detail(_ s: DropPCStats) -> String {
        var parts: [String] = []
        if let gpu = s.gpuName { parts.append(short(gpu)) }
        if let w = s.gpuPower { parts.append("\(Int(w.rounded())) W") }
        if let f = s.fan { parts.append("Fan \(Int(f.rounded()))%") }
        if let used = s.vram, let total = s.vramTotal, total > 0 { parts.append("VRAM \(gb(used))/\(gb(total)) GB") }
        return parts.joined(separator: " · ")
    }

    private func tempColor(_ temp: Double) -> Color {
        temp >= 85 ? LibraryTheme.danger : temp >= 75 ? .orange : LibraryTheme.accentSoft
    }

    /// "NVIDIA GeForce RTX 3060" → "RTX 3060"
    private func short(_ name: String) -> String {
        name.replacingOccurrences(of: "NVIDIA ", with: "").replacingOccurrences(of: "GeForce ", with: "")
    }

    private func gb(_ bytes: Int64) -> String {
        String(format: "%.1f", Double(bytes) / 1_073_741_824)
    }

    private func uptime(_ seconds: Int64) -> String {
        let h = seconds / 3600, m = seconds % 3600 / 60
        return h >= 24 ? "\(h / 24) d \(h % 24) h" : h > 0 ? "\(h) h \(m) min" : "\(m) min"
    }
}

/// Full-screen screenshot with pinch to zoom and Share (Save Image, AirDrop…).
private struct PCScreenshotView: View {
    let shot: DropScreenshot
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        NavigationStack {
            Group {
                if let image = UIImage(contentsOfFile: shot.url.path) {
                    ScrollView([.horizontal, .vertical]) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: UIScreen.main.bounds.width * scale)
                    }
                    .gesture(MagnificationGesture()
                        .onChanged { scale = min(max(lastScale * $0, 1), 6) }
                        .onEnded { _ in lastScale = scale })
                    .onTapGesture(count: 2) {
                        withAnimation { scale = scale > 1 ? 1 : 2.5 }
                        lastScale = scale
                    }
                } else {
                    Text("Couldn't open the screenshot.").foregroundColor(LibraryTheme.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
            .navigationTitle(shot.peer)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { ShareLink(item: shot.url) }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Browsing the PC's files

/// Folders on the PC (Desktop, Downloads… or every drive, as the PC allows). Tap a file to download and open it.
private struct PCFilesBrowser: View {
    let pc: String
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var drop = DropSession.shared
    @State private var preview: URL?

    var body: some View {
        NavigationStack {
            PCFolderView(pc: pc, path: "", title: pc)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                }
        }
        .preferredColorScheme(.dark)
        .quickLookPreview($preview)
        .onReceive(drop.$lastDownload.compactMap { $0 }) { download in
            if download.peer == pc { preview = download.url }
        }
    }
}

private struct PCFolderView: View {
    let pc: String
    let path: String
    let title: String
    @ObservedObject private var drop = DropSession.shared
    @State private var entries: [DropFSEntry] = []
    @State private var loading = true
    @State private var error: String?
    @State private var note: String?
    @State private var query = ""
    @State private var requested: Set<String> = []
    @State private var status: String?

    private var shown: [DropFSEntry] {
        query.isEmpty ? entries : entries.filter { $0.n.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            if let status {
                Text(status).font(.footnote).foregroundColor(LibraryTheme.accentSoft)
            }
            if let note {
                Text(note).font(.footnote).foregroundColor(LibraryTheme.secondary)
            }
            if loading && entries.isEmpty {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            } else if let error, entries.isEmpty {
                Text(error).foregroundColor(LibraryTheme.secondary)
            } else if shown.isEmpty {
                Text(query.isEmpty ? "This folder is empty." : "No matches.").foregroundColor(LibraryTheme.secondary)
            }
            ForEach(shown) { entry in
                if entry.isFolder {
                    NavigationLink {
                        PCFolderView(pc: pc, path: childPath(entry), title: entry.n)
                    } label: {
                        row(entry)
                    }
                    .contextMenu {
                        if !path.isEmpty {
                            Button("Download as ZIP", systemImage: "arrow.down.circle") { download(entry) }
                        }
                    }
                } else {
                    Button { download(entry) } label: { row(entry) }
                        .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.black)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic))
        .refreshable { await load() }
        .task { if entries.isEmpty { await load() } }
    }

    private func row(_ e: DropFSEntry) -> some View {
        let active = transfer(for: e)
        return HStack(spacing: 12) {
            Image(systemName: symbol(e))
                .font(.system(size: 20))
                .foregroundColor(e.isFolder ? LibraryTheme.accent : LibraryTheme.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(e.n).font(.system(size: 15)).foregroundColor(.white).lineLimit(2)
                if let active {
                    ProgressView(value: active.fraction).tint(LibraryTheme.accent)
                } else if let detail = detail(e) {
                    Text(detail).font(.system(size: 12)).foregroundColor(LibraryTheme.secondary)
                }
            }
            Spacer(minLength: 0)
            if !e.isFolder {
                if requested.contains(e.id) && active == nil {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.down.circle").foregroundColor(LibraryTheme.accent)
                }
            }
        }
        .contentShape(Rectangle())
    }

    private func childPath(_ e: DropFSEntry) -> String {
        path.isEmpty ? (e.p ?? e.n) : DropSession.pcPath(path, e.n)
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let result = try await drop.listPC(path, on: pc)
            entries = result.entries
            note = result.note
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func download(_ e: DropFSEntry) {
        requested.insert(e.id)
        status = e.isFolder ? "Zipping “\(e.n)” on \(pc)…" : nil
        Task { @MainActor in
            do {
                try await drop.fetchFromPC(childPath(e), isFolder: e.isFolder, on: pc)
            } catch {
                status = error.localizedDescription
                requested.remove(e.id)
            }
        }
    }

    /// The incoming transfer for this entry, while it's running.
    private func transfer(for e: DropFSEntry) -> DropTransfer? {
        guard requested.contains(e.id) else { return nil }
        let name = e.isFolder ? e.n + ".zip" : e.n
        return drop.transfers.first { $0.name == name && $0.peer == pc && $0.direction == .receiving && $0.state == .active }
    }

    private func detail(_ e: DropFSEntry) -> String? {
        var parts: [String] = []
        if let s = e.s { parts.append(ByteCountFormatter.string(fromByteCount: s, countStyle: .file)) }
        if let date = e.modified { parts.append(date.formatted(date: .abbreviated, time: .shortened)) }
        if path.isEmpty, let p = e.p { parts.append(p) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func symbol(_ e: DropFSEntry) -> String {
        if e.isFolder { return path.isEmpty && (e.p?.count ?? 0) <= 3 ? "internaldrive" : "folder.fill" }
        switch (e.n as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "heic", "gif", "webp", "bmp", "tiff": return "photo"
        case "mp4", "mkv", "mov", "avi", "webm", "m4v": return "film"
        case "mp3", "m4a", "flac", "wav", "aac", "ogg": return "music.note"
        case "zip", "rar", "7z", "tar", "gz": return "doc.zipper"
        case "pdf": return "doc.richtext"
        case "ipa", "exe", "msi", "dmg", "apk": return "shippingbox"
        case "txt", "md", "log", "json", "xml", "csv": return "doc.text"
        default: return "doc"
        }
    }
}
