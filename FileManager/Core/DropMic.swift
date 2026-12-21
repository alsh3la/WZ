//
//  DropMic.swift
//  Grim — Mac Drop
//
//  iPhone as a microphone for the PC (Zoom, Teams, Discord…).
//  The iPhone's built-in mic is captured with AVAudioEngine (an AVAudioSinkNode, so each IO cycle of ~10 ms arrives
//  right away), converted to 48 kHz mono 16-bit PCM, cut into 20 ms packets and sent over the encrypted Drop link:
//    mic{name:"start", rate:48000} → done / failed{reason}   ·   audio records [24][pcm]   ·   mic{name:"stop"}
//  On the PC, Grim plays it into VB-Audio Virtual Cable ("CABLE Input"); Zoom then uses "CABLE Output" as its mic.
//  Keeps running with the screen locked (UIBackgroundModes audio). Noise reduction = Apple's voice processing.
//  If the link backs up (> 240 ms queued), packets are dropped instead of letting the delay grow.
// RS

import Foundation
import AVFoundation
import SwiftUI

@MainActor
final class DropMic: ObservableObject {
    static let shared = DropMic()

    enum State: Equatable { case off, starting, live, failed(String) }

    @Published private(set) var state: State = .off
    /// The PC receiving the audio.
    @Published private(set) var pc: String?
    /// 0…1, for the level meter. Kept out of @Published on purpose: it changes ~10×/s, and re-rendering the row that
    /// holds Mute/Stop that often made iOS cancel their taps (ScrollView delays touches). Only DropMicMeter watches it.
    private var level: Float {
        get { DropMicLevel.shared.value }
        set { DropMicLevel.shared.value = newValue }
    }
    @Published var muted = false {
        didSet { pump?.setMuted(muted) }
    }
    @Published var noiseReduction: Bool = UserDefaults.standard.object(forKey: "dropMic.voiceProcessing") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(noiseReduction, forKey: "dropMic.voiceProcessing")
            if state == .live { restartEngine() }
        }
    }

    private var engine: AVAudioEngine?
    private var pump: DropMicPump?
    private var observers: [NSObjectProtocol] = []

    private init() {}

    func isLive(on name: String) -> Bool { state == .live && pc == name }

    // MARK: Start / stop

    func start(on name: String) async {
        if state == .live || state == .starting { await stop() }
        state = .starting
        pc = name

        guard await AVAudioApplication.requestRecordPermission() else {
            fail("Allow the microphone for Grim in Settings › Privacy › Microphone.")
            return
        }
        do {
            try await DropSession.shared.micControl("start", on: name)
        } catch {
            fail(error.localizedDescription)
            return
        }
        do {
            try startEngine()
            state = .live
            observe()
        } catch {
            try? await DropSession.shared.micControl("stop", on: name)
            fail("Couldn't start the microphone: \(error.localizedDescription)")
        }
    }

    func stop() async {
        let name = pc
        teardownEngine()
        removeObservers()
        state = .off
        level = 0
        muted = false
        if let name { try? await DropSession.shared.micControl("stop", on: name) }
        pc = nil
        restoreSession()
    }

    private func fail(_ message: String) {
        teardownEngine()
        removeObservers()
        state = .failed(message)
        level = 0
        pc = nil
        restoreSession()
    }

    // MARK: Engine

    private func startEngine() throws {
        guard let name = pc, let link = DropSession.shared.micLink(name) else { throw DropError.notConnectedTo(pc ?? "the PC") }

        DropKeepAlive.shared.pauseForMic(true)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: noiseReduction ? .voiceChat : .default, options: [.mixWithOthers])
        try? session.setPreferredSampleRate(48_000)
        try? session.setPreferredIOBufferDuration(0.01)
        try session.setActive(true)
        if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try? session.setPreferredInput(builtIn)
        }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        if noiseReduction { try input.setVoiceProcessingEnabled(true) }
        let hw = input.outputFormat(forBus: 0)
        guard hw.sampleRate > 0, hw.channelCount > 0,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: hw.sampleRate, channels: 1, interleaved: false)
        else { throw DropError.rejected("No microphone input.") }

        let pump = try DropMicPump(link: link, input: mono, muted: muted,
                                   onLevel: { [weak self] value in Task { @MainActor in self?.level = value } },
                                   onLost: { [weak self] in Task { @MainActor in self?.fail("Lost the connection to the PC.") } })
        let sink = AVAudioSinkNode { _, frames, buffers -> OSStatus in
            pump.capture(buffers, frames: frames)
            return noErr
        }
        engine.attach(sink)
        engine.connect(input, to: sink, format: hw)
        engine.mainMixerNode.outputVolume = 0      // gives the engine an output path (voice processing needs one); silent
        engine.prepare()
        try engine.start()

        self.engine = engine
        self.pump = pump
    }

    private func teardownEngine() {
        engine?.stop()
        engine = nil
        pump?.close()
        pump = nil
    }

    private func restartEngine() {
        guard state == .live else { return }
        teardownEngine()
        do { try startEngine() }
        catch { fail("The microphone stopped: \(error.localizedDescription)") }
    }

    private func restoreSession() {
        if DropKeepAlive.shared.enabled {
            DropKeepAlive.shared.pauseForMic(false)
        } else {
            DropKeepAlive.shared.pauseForMic(false)
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }

    // MARK: Interruptions (calls, Siri), route and media-services changes

    private func observe() {
        removeObservers()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                self?.restartEngine()
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restartEngine() }
        })
        if let engine {
            observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.restartEngine() }
            })
        }
    }

    private func removeObservers() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }
}

// MARK: - Capture → 48 kHz Int16 → 20 ms packets → Drop link

/// Thread-safe: `capture` runs on the audio IO thread, the rest on a serial queue.
final class DropMicPump: @unchecked Sendable {
    static let rate: Double = 48_000
    static let packetFrames = 960            // 20 ms
    static let maxInFlight = 12              // 240 ms queued → drop

    private let link: DropLink
    private let input: AVAudioFormat
    private let output: AVAudioFormat
    private let converter: AVAudioConverter
    private let queue = DispatchQueue(label: "grim.dropmic", qos: .userInteractive)
    private let onLevel: @Sendable (Float) -> Void
    private let onLost: @Sendable () -> Void

    // queue-only state
    private var pending: [Int16] = []
    private var inFlight = 0
    private var failures = 0
    private var muted: Bool
    private var closed = false
    private var lastLevelAt = Date.distantPast

    init(link: DropLink, input: AVAudioFormat, muted: Bool,
         onLevel: @escaping @Sendable (Float) -> Void, onLost: @escaping @Sendable () -> Void) throws {
        guard let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Self.rate, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: input, to: output)
        else { throw DropError.rejected("Unsupported microphone format.") }
        self.link = link
        self.input = input
        self.output = output
        self.converter = converter
        self.muted = muted
        self.onLevel = onLevel
        self.onLost = onLost
        pending.reserveCapacity(Self.packetFrames * 4)
    }

    func setMuted(_ value: Bool) { queue.async { self.muted = value } }
    func close() { queue.async { self.closed = true } }

    /// Audio IO thread: copy channel 0 and hand it off.
    func capture(_ buffers: UnsafePointer<AudioBufferList>, frames: AVAudioFrameCount) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffers))
        guard frames > 0, let first = list.first, let data = first.mData else { return }
        let count = min(Int(frames), Int(first.mDataByteSize) / MemoryLayout<Float>.size)
        let samples = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count))
        queue.async { self.process(samples) }
    }

    private func process(_ samples: [Float]) {
        guard !closed, !samples.isEmpty,
              let inBuffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(samples.count)),
              let dst = inBuffer.floatChannelData?[0] else { return }
        inBuffer.frameLength = AVAudioFrameCount(samples.count)
        for i in 0..<samples.count { dst[i] = samples[i] }

        let ratio = output.sampleRate / input.sampleRate
        let capacity = AVAudioFrameCount(Double(samples.count) * ratio) + 64
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return }
        var provided = false
        var error: NSError?
        converter.convert(to: outBuffer, error: &error) { _, status in
            if provided { status.pointee = .noDataNow; return nil }
            provided = true
            status.pointee = .haveData
            return inBuffer
        }
        guard error == nil, let out = outBuffer.int16ChannelData?[0], outBuffer.frameLength > 0 else { return }
        pending.append(contentsOf: UnsafeBufferPointer(start: out, count: Int(outBuffer.frameLength)))

        while pending.count >= Self.packetFrames {
            let chunk = pending.prefix(Self.packetFrames)
            pending.removeFirst(Self.packetFrames)
            reportLevel(chunk)
            send(chunk)
        }
    }

    private func reportLevel(_ chunk: ArraySlice<Int16>) {
        let now = Date()
        guard now.timeIntervalSince(lastLevelAt) >= 0.1 else { return }
        lastLevelAt = now
        if muted { onLevel(0); return }
        var sum: Float = 0
        for s in chunk { let v = Float(s) / 32768; sum += v * v }
        let rms = sqrt(sum / Float(chunk.count))
        // ≈ -50 dB … 0 dB → 0 … 1
        let db = 20 * log10(max(rms, 0.000_01))
        onLevel(min(max((db + 50) / 50, 0), 1))
    }

    private func send(_ chunk: ArraySlice<Int16>) {
        guard inFlight < Self.maxInFlight else { return }      // the link is behind: drop, don't build up delay
        var packet = Data(count: chunk.count * 2)
        if !muted {
            packet.withUnsafeMutableBytes { raw in
                let p = raw.bindMemory(to: Int16.self)
                for (i, s) in chunk.enumerated() { p[i] = s.littleEndian }
            }
        }
        inFlight += 1
        // Sealed and queued right here, so packets leave in order.
        link.sendAudio(packet) { [weak self] error in
            self?.queue.async {
                guard let self else { return }
                self.inFlight -= 1
                if error == nil { self.failures = 0 } else {
                    self.failures += 1
                    if self.failures == 25, !self.closed { self.closed = true; self.onLost() }
                }
            }
        }
    }
}

// MARK: - Mac Drop › PC card row

/// "Use as Microphone" for one PC (shown when its Grim lists "mic").
struct DropMicRow: View {
    let pc: String
    @ObservedObject private var mic = DropMic.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if mic.isLive(on: pc) {
                HStack(spacing: 10) {
                    Image(systemName: mic.muted ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(mic.muted ? LibraryTheme.danger : LibraryTheme.accent)
                        .frame(width: 22)
                    DropMicMeter()
                }
                HStack(spacing: 8) {
                    Button { mic.muted.toggle() } label: {
                        Label(mic.muted ? "Unmute" : "Mute", systemImage: mic.muted ? "mic.fill" : "mic.slash.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .tint(mic.muted ? LibraryTheme.danger : LibraryTheme.accent)
                    Button { Task { await mic.stop() } } label: {
                        Label("Stop", systemImage: "stop.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent).tint(LibraryTheme.danger)
                }
                Toggle(isOn: $mic.noiseReduction) {
                    Text("Noise reduction").font(.system(size: 13)).foregroundColor(.white)
                }
                .tint(LibraryTheme.accent)
                Text("In Zoom (or Teams, Discord…) on \(pc), choose “CABLE Output” as the microphone. Works with the screen locked.")
                    .font(.system(size: 11)).foregroundColor(LibraryTheme.secondary)
            } else {
                Button { Task { await mic.start(on: pc) } } label: {
                    HStack(spacing: 6) {
                        if mic.state == .starting && mic.pc == pc { ProgressView().controlSize(.small) }
                        else { Image(systemName: "mic.fill") }
                        Text(mic.state == .starting && mic.pc == pc ? "Starting…" : "Use as Microphone")
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.bordered).tint(LibraryTheme.accent)
                .disabled(mic.state == .starting)
                if case .failed(let message) = mic.state {
                    Text(message).font(.system(size: 12)).foregroundColor(LibraryTheme.danger)
                } else if mic.state == .live, let other = mic.pc {
                    Text("The microphone is on for \(other).").font(.system(size: 11)).foregroundColor(LibraryTheme.secondary)
                }
            }
        }
    }
}

/// Only the meter re-renders with the level (see `DropMic.level`).
@MainActor
final class DropMicLevel: ObservableObject {
    static let shared = DropMicLevel()
    @Published var value: Float = 0
}

private struct DropMicMeter: View {
    @ObservedObject private var meter = DropMicLevel.shared
    private var level: Float { meter.value }

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule()
                    .fill(level > 0.85 ? LibraryTheme.danger : LibraryTheme.accent)
                    .frame(width: max(g.size.width * CGFloat(level), 4))
                    .animation(.linear(duration: 0.08), value: level)
            }
        }
        .frame(height: 6)
    }
}
