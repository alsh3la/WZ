//
//  LibraryDropView.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//


//
//  LibraryDropView.swift
//  Library tab: "Mac Drop" — drop / pick files and send them to your Mac (and receive from it).
//  Uses DropSession.swift. Received files land in Documents/Mac Drop.
//

import SwiftUI
import UniformTypeIdentifiers

struct LibraryDropView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var drop = DropSession.shared

    @State private var targeted = false
    @State private var showImporter = false
    @State private var showLocalPicker = false
    @State private var errorText: String?
    @State private var clipStatus: String?
    @State private var powerStatus: String?
    @State private var pendingPower: PendingPower?
    @State private var shotBusy: String?
    @State private var boostBusy: String?

    private struct PendingPower: Identifiable {
        let action: DropPowerAction
        let pc: String
        var id: String { pc + action.rawValue }
    }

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

    private var peers: [DropPeer] {
        drop.nearby + drop.connected.filter { !drop.nearby.contains($0) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    LibraryHeader(eyebrow: "Library · Mac", title: "Mac Drop")
                        .padding(.bottom, 10)

                    LibrarySectionLabel("Devices")
                    devicesCard

                    LibrarySectionLabel("PC").padding(.top, 10)
                    pcCard

                    LibrarySectionLabel("Send").padding(.top, 10)
                    dropZone

                    LibrarySectionLabel("Clipboard").padding(.top, 10)
                    clipboardCard

                    if !drop.transfers.isEmpty {
                        HStack {
                            LibrarySectionLabel("Transfers")
                            Button("Clear") { drop.clearFinished() }
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(LibraryTheme.accent)
                        }
                        .padding(.top, 10)
                        transfersCard
                    }

                    Text("Received files are saved in Library › Mac Drop. Open “Drop” on your Mac or PC, on the same Wi-Fi.")
                        .font(.system(size: 12))
                        .foregroundColor(LibraryTheme.secondary)
                        .padding(.horizontal, 4).padding(.top, 6)

                    if let e = drop.lastError {
                        Label(e, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 13)).foregroundColor(LibraryTheme.danger)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
            .libraryBackground()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.fontWeight(.semibold).foregroundColor(LibraryTheme.accent)
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.item, .folder],
                          allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                send(urls, scoped: true)
            }
            .sheet(isPresented: $showLocalPicker) {
                DriveLocalPicker { urls in send(urls, scoped: false) }
            }
            .sheet(item: $drop.lastScreenshot) { shot in
                PCScreenshotView(shot: shot)
            }
            .alert("Drop", isPresented: Binding(get: { errorText != nil },
                                                set: { if !$0 { errorText = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorText ?? "") }
            .alert("Pair with “\(drop.pendingInvite?.peer.displayName ?? "device")”?",
                   isPresented: Binding(get: { drop.pendingInvite != nil }, set: { _ in })) {
                Button("Always Allow") {
                    if let i = drop.pendingInvite { drop.respond(i, accept: true, remember: true) }
                }
                Button("Allow Once") {
                    if let i = drop.pendingInvite { drop.respond(i, accept: true, remember: false) }
                }
                Button("Decline", role: .cancel) {
                    if let i = drop.pendingInvite { drop.respond(i, accept: false, remember: false) }
                }
            } message: {
                Text("Check that “\(drop.pendingInvite?.peer.displayName ?? "the other device")” shows the same code:\n\n\(drop.pendingInvite?.code ?? "")\n\nIf the codes don't match, decline.")
            }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
        .onAppear {
            Self.configureDrop()
            drop.start()
        }
        .onDisappear {
            // Keep listening while a transfer is running, or while clipboard sync is on.
            if !drop.clipboardSync && !drop.transfers.contains(where: { $0.state == .active }) { drop.stop() }
        }
    }

    // MARK: Devices

    private var devicesCard: some View {
        VStack(spacing: 0) {
            if peers.isEmpty {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Looking for your devices…")
                        .font(.system(size: 15)).foregroundColor(LibraryTheme.secondary)
                    Spacer()
                }
                .padding(16)
            } else {
                ForEach(Array(peers.enumerated()), id: \.element) { i, peer in
                    if i > 0 { Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 70) }
                    Button { drop.invite(peer) } label: { deviceRow(peer) }
                        .buttonStyle(.plain)
                }
            }
        }
        .libraryCard()
        .animation(.smooth(duration: 0.25), value: peers.count)
    }

    private func deviceRow(_ peer: DropPeer) -> some View {
        let isConnected = drop.connected.contains(peer)
        let isConnecting = drop.connecting.contains(peer)
        return HStack(spacing: 14) {
            LibraryIconTile(symbol: "laptopcomputer", side: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(peer.displayName).font(.system(size: 17, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                Text(isConnected ? "Connected" : isConnecting ? "Connecting…" : "Tap to connect")
                    .font(.system(size: 14))
                    .foregroundColor(isConnected ? LibraryTheme.accentSoft : LibraryTheme.secondary)
            }
            Spacer()
            if isConnecting { ProgressView() }
            else if isConnected { Image(systemName: "checkmark.circle.fill").foregroundColor(LibraryTheme.accent) }
        }
        .padding(16)
        .contentShape(Rectangle())
    }

    // MARK: PC power

    private var pcNames: [String] {
        Array(Set(drop.wakeInfo.keys).union(drop.connected.map(\.displayName))).sorted()
    }

    private var pcCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            if pcNames.isEmpty {
                Text("Connect to your PC once while it's on. Grim remembers it, so you can wake it, put it to sleep, restart or shut it down from here.")
                    .font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
            }
            ForEach(pcNames, id: \.self) { name in
                pcRow(name)
                if name != pcNames.last { Divider().overlay(Color.white.opacity(0.08)) }
            }
            if let powerStatus {
                Text(powerStatus).font(.system(size: 13)).foregroundColor(LibraryTheme.accentSoft)
            }
            Text("On the PC, turn on “Power control” and “Screenshots” in Drop. Wake needs Wake-on-LAN on in the BIOS and network adapter. Also in Shortcuts: “Wake PC” and “PC Power”.")
                .font(.system(size: 12)).foregroundColor(LibraryTheme.secondary)
        }
        .padding(16)
        .libraryCard()
        .onAppear { if !pcNames.isEmpty { DropNotifier.requestPermission() } }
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

    private func pcRow(_ name: String) -> some View {
        let online = drop.connected.contains { $0.displayName == name }
        let canWake = drop.wakeInfo[name] != nil
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "desktopcomputer").font(.system(size: 18)).foregroundColor(LibraryTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                    Text(online ? "Connected" : "Offline or asleep")
                        .font(.system(size: 12)).foregroundColor(online ? LibraryTheme.accentSoft : LibraryTheme.secondary)
                }
                Spacer()
                if canWake && !online {
                    Button { wakePC(name) } label: {
                        Label("Wake", systemImage: "bolt.fill").font(.system(size: 14, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(LibraryTheme.accent)
                }
            }
            if online {
                HStack(spacing: 8) {
                    ForEach([DropPowerAction.sleep, .lock, .restart, .shutdown], id: \.self) { action in
                        Button {
                            if action == .shutdown || action == .restart { pendingPower = PendingPower(action: action, pc: name) }
                            else { runPower(action, on: name) }
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: action.symbol).font(.system(size: 16, weight: .semibold))
                                Text(action.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                        }
                        .buttonStyle(.bordered)
                        .tint(action == .shutdown ? LibraryTheme.danger : LibraryTheme.accent)
                    }
                }
                PCStatsView(name: name)
                Button { takeScreenshot(name) } label: {
                    HStack(spacing: 6) {
                        if shotBusy == name { ProgressView().controlSize(.small) }
                        else { Image(systemName: "camera.viewfinder") }
                        Text(shotBusy == name ? "Taking screenshot…" : "Screenshot")
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.bordered).tint(LibraryTheme.accent)
                .disabled(shotBusy != nil)
                HStack(spacing: 8) {
                    Button { runBoost("boost", on: name) } label: {
                        HStack(spacing: 6) {
                            if boostBusy == name + "boost" { ProgressView().controlSize(.small) }
                            else { Image(systemName: "bolt.fill") }
                            Text("Game Boost")
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent).tint(LibraryTheme.accent)
                    Button { runBoost("reopen", on: name) } label: {
                        HStack(spacing: 6) {
                            if boostBusy == name + "reopen" { ProgressView().controlSize(.small) }
                            else { Image(systemName: "arrow.uturn.backward") }
                            Text("Reopen Apps")
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered).tint(LibraryTheme.accent)
                }
                .disabled(boostBusy != nil)
            }
        }
        .contextMenu {
            if online { Button("Cancel Shutdown", systemImage: "xmark.circle") { runPower(.cancel, on: name) } }
            if canWake { Button("Forget Network Address", systemImage: "trash", role: .destructive) { drop.forgetWakeInfo(name) } }
        }
    }

    private func runPower(_ action: DropPowerAction, on name: String) {
        Task { @MainActor in
            do {
                try await drop.sendPower(action, to: name)
                powerStatus = "\(action.title): sent to \(name)."
            } catch {
                powerStatus = error.localizedDescription
            }
        }
    }

    private func runBoost(_ action: String, on name: String) {
        boostBusy = name + action
        Task { @MainActor in
            defer { boostBusy = nil }
            do { powerStatus = try await drop.gameBoost(action, on: name) }
            catch { powerStatus = error.localizedDescription }
        }
    }

    private func takeScreenshot(_ name: String) {
        shotBusy = name
        Task { @MainActor in
            defer { shotBusy = nil }
            do { try await drop.requestScreenshot(from: name) }
            catch { powerStatus = error.localizedDescription }
        }
    }

    private func wakePC(_ name: String) {
        do {
            try drop.wake(name)
            powerStatus = "Wake signal sent to \(name). It can take 10–30 seconds to start."
        } catch {
            powerStatus = error.localizedDescription
        }
    }

    // MARK: Clipboard

    private var clipboardCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            Toggle(isOn: $drop.clipboardSync) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Clipboard sync").font(.system(size: 17, weight: .semibold)).foregroundColor(.white)
                    Text("Keeps Drop on while Grim is open, so text copied on your PC lands on this iPhone's clipboard.")
                        .font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
                }
            }
            .tint(LibraryTheme.accent)

            HStack(spacing: 12) {
                PasteButton(payloadType: String.self) { strings in
                    guard let text = strings.first, !text.isEmpty else { return }
                    Task { @MainActor in
                        let names = await drop.sendClipboard(text)
                        clipStatus = names.isEmpty ? "Not delivered." : "Sent to \(names.joined(separator: ", "))."
                    }
                }
                .buttonBorderShape(.capsule)
                .tint(LibraryTheme.accent)
                .disabled(drop.connected.isEmpty)

                if let clipStatus {
                    Text(clipStatus).font(.system(size: 13)).foregroundColor(LibraryTheme.accentSoft).lineLimit(1)
                }
            }

            if let clip = drop.lastClip {
                Divider().overlay(Color.white.opacity(0.08))
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("From \(clip.from) · ").font(.system(size: 12)).foregroundColor(LibraryTheme.secondary)
                            + Text(clip.date, style: .relative).font(.system(size: 12)).foregroundColor(LibraryTheme.secondary)
                        Spacer()
                        Button("Copy") { UIPasteboard.general.string = clip.text }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(LibraryTheme.accent)
                    }
                    Text(clip.text).font(.system(size: 15)).foregroundColor(.white).lineLimit(3)
                }
            }

            Text("Send from anywhere: in Shortcuts add “Send Clipboard to PC”, then set it in Settings › Accessibility › Touch › Back Tap.")
                .font(.system(size: 12)).foregroundColor(LibraryTheme.secondary)
        }
        .padding(16)
        .libraryCard()
    }

    // MARK: Drop zone

    private var dropZone: some View {
        let ready = !drop.connected.isEmpty
        return VStack(spacing: 16) {
            VStack(spacing: 10) {
                Image(systemName: targeted ? "arrow.down.doc.fill" : "arrow.down.doc")
                    .font(.system(size: 34, weight: .light))
                    .foregroundColor(LibraryTheme.accentSoft)
                    .symbolEffect(.bounce, value: targeted)
                Text(ready ? "Drop files here" : "Connect to a device first")
                    .font(.system(size: 17, weight: .semibold)).foregroundColor(.white)
                Text(ready ? "Drag from Files or another app, or pick below"
                           : "Files can be sent once a device shows “Connected”")
                    .font(.system(size: 13)).foregroundColor(LibraryTheme.secondary)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                pill("Files", "folder") { showImporter = true }
                pill("Library", "square.grid.2x2") { showLocalPicker = true }
            }
        }
        .padding(.vertical, 26).padding(.horizontal, 18)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: LibraryTheme.corner, style: .continuous)
                .fill(targeted ? LibraryTheme.tile : LibraryTheme.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: LibraryTheme.corner, style: .continuous)
                .strokeBorder(targeted ? LibraryTheme.accent : LibraryTheme.accent.opacity(0.35),
                              style: StrokeStyle(lineWidth: 1.5, dash: [7, 6]))
        )
        .opacity(ready ? 1 : 0.6)
        .animation(.easeOut(duration: 0.15), value: targeted)
        .dropDestination(for: URL.self) { urls, _ in
            send(urls, scoped: true)
            return true
        } isTargeted: { targeted = $0 }
    }

    private func pill(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 22).padding(.vertical, 11)
                .background(Capsule().fill(LibraryTheme.accent))
        }
        .buttonStyle(.plain)
    }

    // MARK: Transfers

    private var transfersCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(drop.transfers.enumerated()), id: \.element.id) { i, t in
                if i > 0 { Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 70) }
                transferRow(t)
            }
        }
        .libraryCard()
    }

    private func transferRow(_ t: DropTransfer) -> some View {
        HStack(spacing: 14) {
            LibraryIconTile(symbol: t.direction == .sending ? "arrow.up" : "arrow.down", side: 42)
            VStack(alignment: .leading, spacing: 5) {
                Text(t.name).font(.system(size: 16, weight: .medium)).foregroundColor(.white).lineLimit(1)
                switch t.state {
                case .active:
                    ProgressView(value: t.fraction).tint(LibraryTheme.accent)
                case .done:
                    Text(t.direction == .sending ? "Sent to \(t.peer)" : "Received from \(t.peer)")
                        .font(.system(size: 13)).foregroundColor(LibraryTheme.accentSoft)
                case .failed(let message):
                    Text(message).font(.system(size: 13)).foregroundColor(LibraryTheme.danger).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
    }

    // MARK: Sending

    /// Files go as they are; folders are zipped first (LibraryZip) and the temp zip is removed afterwards.
    private func send(_ urls: [URL], scoped: Bool) {
        let peers = drop.connected
        guard !peers.isEmpty else {
            errorText = "No device is connected. Open Drop on your Mac or PC and wait for “Connected”."
            return
        }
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

// MARK: - PC monitoring

/// CPU / RAM / GPU of a connected PC, refreshed every 3 s while visible.
private struct PCStatsView: View {
    let name: String
    @ObservedObject private var drop = DropSession.shared
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let s = drop.pcStats[name] {
                if let cpu = s.cpu { meter("CPU", "\(Int(cpu.rounded()))%", cpu / 100) }
                if let used = s.ram, let total = s.ramTotal, total > 0 {
                    meter("RAM", "\(gb(used)) / \(gb(total)) GB", Double(used) / Double(total))
                }
                if let gpu = s.gpu {
                    meter(s.gpuName.map(short) ?? "GPU", gpuDetail(s, gpu), gpu / 100, tint: tempColor(s.gpuTemp))
                }
                if let used = s.vram, let total = s.vramTotal, total > 0 {
                    meter("VRAM", "\(gb(used)) / \(gb(total)) GB", Double(used) / Double(total))
                }
                if let up = s.uptime {
                    Text("Up \(uptime(up))").font(.system(size: 11)).foregroundColor(LibraryTheme.secondary)
                }
            } else if let error {
                Text(error).font(.system(size: 12)).foregroundColor(LibraryTheme.secondary)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading status…").font(.system(size: 12)).foregroundColor(LibraryTheme.secondary)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.04)))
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

    private func meter(_ title: String, _ value: String, _ fraction: Double, tint: Color = LibraryTheme.accent) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                Spacer()
                Text(value).font(.system(size: 12, design: .rounded).monospacedDigit()).foregroundColor(LibraryTheme.secondary)
            }
            ProgressView(value: min(max(fraction, 0), 1)).tint(tint)
        }
    }

    private func gpuDetail(_ s: DropPCStats, _ gpu: Double) -> String {
        var parts = ["\(Int(gpu.rounded()))%"]
        if let t = s.gpuTemp { parts.append("\(Int(t.rounded()))°C") }
        if let w = s.gpuPower { parts.append("\(Int(w.rounded())) W") }
        if let f = s.fan { parts.append("fan \(Int(f.rounded()))%") }
        return parts.joined(separator: " · ")
    }

    private func tempColor(_ temp: Double?) -> Color {
        guard let temp else { return LibraryTheme.accent }
        return temp >= 85 ? LibraryTheme.danger : temp >= 75 ? .orange : LibraryTheme.accent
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
        return h >= 24 ? "\(h / 24)d \(h % 24)h" : h > 0 ? "\(h)h \(m)m" : "\(m)m"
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
