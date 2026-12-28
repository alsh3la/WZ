//
//  ScreenMeterView.swift
//  Grim
//
//  Screen meter: measures a PC screen with the iPhone camera, together with
//  Grim PC Health (repo alsh3la/GrimPc, page "Screen").
//
//    • Scan the code on the PC, lean the phone against something, press Measure
//    • The PC shows 19 gray patches; each is captured as Bayer RAW with locked
//      exposure, so the numbers are straight from the sensor (no tone curve,
//      no HDR, no white balance)
//    • Only averages are sent, to the PC on the same network. No photo is kept.
//
//  Wire-up: MenuView `.screenMeter`, and grim://screen-meter?url=… in IncomingURLRouter.
//

import AVFoundation
import SwiftUI
import UIKit

// MARK: - Talking to the PC

/// The short-lived server Grim PC Health opens while its measuring window is open.
struct ScreenMeterLink {
    let base: URL

    struct Next: Decodable {
        let index: Int
        let ready: Bool
        let done: Bool
        let error: String
        let patches: Int
    }

    struct Reading: Encodable {
        let index: Int
        let rgb: [Double]
        let neutral: [Double]
    }

    private struct Failure: Decodable { let error: String }

    /// Accepts only the address from the code: http on a private network, path /s/<token>/.
    init?(_ text: String) {
        guard let url = URL(string: text), url.scheme == "http", let host = url.host,
              Self.isLocal(host), url.pathComponents.count >= 3, url.pathComponents[1] == "s" else { return nil }
        base = url.absoluteString.hasSuffix("/") ? url : url.appendingPathComponent("", isDirectory: true)
    }

    private static func isLocal(_ host: String) -> Bool {
        let p = host.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 100 && (64...127).contains(p[1])) || (p[0] == 169 && p[1] == 254)
    }

    private func send(_ path: String, body: Data?) async throws -> Data {
        var request = URLRequest(url: base.appendingPathComponent(path), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ScreenMeterError.message((try? JSONDecoder().decode(Failure.self, from: data))?.error ?? "The PC closed the measuring window.")
        }
        return data
    }

    func join(_ name: String) async throws { _ = try await send("join", body: JSONEncoder().encode(["name": name])) }
    func next() async throws -> Next { try JSONDecoder().decode(Next.self, from: await send("next", body: nil)) }
    func report(_ reading: Reading) async throws { _ = try await send("reading", body: JSONEncoder().encode(reading)) }
    func stop() async { _ = try? await send("stop", body: Data("{}".utf8)) }
}

enum ScreenMeterError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let text) = self { return text }
        return nil
    }
}

// MARK: - Camera

/// One RAW picture, averaged over its middle.
struct ScreenMeterSample {
    var rgb: [Double]       // sensor values
    var full: Double        // the most a pixel can hold
    var neutral: [Double]   // what D65 white gives on this sensor; empty when the camera doesn't say

    /// How close the brightest color is to its limit, 0…1.
    var level: Double { (rgb.max() ?? 0) / full }
}

final class ScreenMeterCamera: NSObject, @unchecked Sendable {
    let session = AVCaptureSession()
    var onCode: ((String) -> Void)?

    private let queue = DispatchQueue(label: "grim.screen-meter")
    private let photos = AVCapturePhotoOutput()
    private let codes = AVCaptureMetadataOutput()
    private var device: AVCaptureDevice?
    private var waiting: CheckedContinuation<ScreenMeterSample, Error>?

    func start() async throws {
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            throw ScreenMeterError.message("Grim can't use the camera. Allow it in Settings, Privacy & Security, Camera.")
        }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try self.configure()
                    self.session.startRunning()
                    done.resume()
                } catch {
                    done.resume(throwing: error)
                }
            }
        }
    }

    func stop() {
        queue.async {
            self.session.stopRunning()
            self.waiting?.resume(throwing: CancellationError())
            self.waiting = nil
        }
    }

    private func configure() throws {
        guard device == nil else { return }
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            throw ScreenMeterError.message("This device has no camera that can measure.")
        }
        let input = try AVCaptureDeviceInput(device: camera)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(photos), session.canAddOutput(codes) else {
            throw ScreenMeterError.message("The camera is in use by something else.")
        }
        session.addInput(input)
        session.addOutput(photos)
        session.addOutput(codes)
        codes.setMetadataObjectsDelegate(self, queue: .main)
        if codes.availableMetadataObjectTypes.contains(.qr) { codes.metadataObjectTypes = [.qr] }
        device = camera
    }

    /// Finds an exposure where the white patch fills about two thirds of the sensor's range, then keeps it.
    func lockExposure() async throws -> ScreenMeterSample {
        guard let device else { throw ScreenMeterError.message("The camera isn't ready.") }
        let format = device.activeFormat
        let shortest = CMTimeGetSeconds(format.minExposureDuration)
        let longest = min(CMTimeGetSeconds(format.maxExposureDuration), 0.1)
        // Long enough to cover several refreshes of the screen, so flicker averages out.
        var seconds = min(max(1.0 / 25, shortest), longest)
        var iso = Double(format.minISO)
        try await set(seconds: seconds, iso: iso, first: true)
        var sample = try await capture()
        for _ in 0..<8 {
            if (0.45...0.8).contains(sample.level) { return sample }
            // Clipped: the true value is unknown, so step down well.
            var factor = sample.level > 0.95 ? 0.35 : 0.65 / max(sample.level, 0.002)
            factor = min(max(factor, 0.1), 16)
            let wanted = seconds * iso * factor
            iso = min(max(wanted / (1.0 / 25), Double(format.minISO)), Double(format.maxISO))
            seconds = min(max(wanted / iso, shortest), longest)
            try await set(seconds: seconds, iso: iso, first: false)
            sample = try await capture()
        }
        guard (0.2...0.9).contains(sample.level) else {
            throw ScreenMeterError.message(sample.level > 0.9 ? "The screen is too bright for the camera. Move the phone back a little." : "The camera hardly sees the screen. Point it at the middle.")
        }
        return sample
    }

    private func set(seconds: Double, iso: Double, first: Bool) async throws {
        guard let device else { return }
        try device.lockForConfiguration()
        if first {
            if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
            if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
            device.isSubjectAreaChangeMonitoringEnabled = false
        }
        guard device.isExposureModeSupported(.custom) else {
            device.unlockForConfiguration()
            throw ScreenMeterError.message("This camera's exposure can't be fixed.")
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            device.setExposureModeCustom(duration: CMTime(seconds: seconds, preferredTimescale: 1_000_000), iso: Float(iso)) { _ in done.resume() }
        }
        device.unlockForConfiguration()
        try await Task.sleep(for: .milliseconds(120))
    }

    func unlock() {
        guard let device, (try? device.lockForConfiguration()) != nil else { return }
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
        device.unlockForConfiguration()
    }

    func capture() async throws -> ScreenMeterSample {
        try await withCheckedThrowingContinuation { done in
            queue.async {
                guard self.session.isRunning, self.waiting == nil else {
                    done.resume(throwing: ScreenMeterError.message("The camera stopped. Try again."))
                    return
                }
                guard let raw = self.photos.availableRawPhotoPixelFormatTypes.first(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }) else {
                    done.resume(throwing: ScreenMeterError.message("This iPhone's camera doesn't give RAW pictures."))
                    return
                }
                self.waiting = done
                let settings = AVCapturePhotoSettings(rawPixelFormatType: raw)
                settings.photoQualityPrioritization = .speed // the only one Bayer RAW takes
                settings.flashMode = .off
                self.photos.capturePhoto(with: settings, delegate: self)
            }
        }
    }

    private func finish(_ result: Result<ScreenMeterSample, Error>) {
        queue.async {
            self.waiting?.resume(with: result)
            self.waiting = nil
        }
    }

    // MARK: Reading the sensor

    /// Which color sits at (0,0), (1,0), (0,1), (1,1) of each 2×2 block: 0 red, 1 green, 2 blue.
    private static func pattern(_ type: OSType) -> [Int]? {
        switch type {
        case kCVPixelFormatType_14Bayer_RGGB: return [0, 1, 1, 2]
        case kCVPixelFormatType_14Bayer_BGGR: return [2, 1, 1, 0]
        case kCVPixelFormatType_14Bayer_GRBG: return [1, 0, 2, 1]
        case kCVPixelFormatType_14Bayer_GBRG: return [1, 2, 0, 1]
        default: return nil
        }
    }

    static func average(_ buffer: CVPixelBuffer) -> [Double]? {
        guard let colors = pattern(CVPixelBufferGetPixelFormatType(buffer)) else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let start = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        // The middle third, from an even corner so the pattern stays in step.
        let x0 = (width / 3) & ~1, x1 = (width * 2 / 3) & ~1
        let y0 = (height / 3) & ~1, y1 = (height * 2 / 3) & ~1
        var sum = [UInt64](repeating: 0, count: 3)
        var count = [UInt64](repeating: 0, count: 3)
        for y in stride(from: y0, to: y1, by: 2) {
            let top = start.advanced(by: y * row).assumingMemoryBound(to: UInt16.self)
            let bottom = start.advanced(by: (y + 1) * row).assumingMemoryBound(to: UInt16.self)
            var a: UInt64 = 0, b: UInt64 = 0, c: UInt64 = 0, d: UInt64 = 0
            for x in stride(from: x0, to: x1, by: 2) {
                a += UInt64(UInt16(littleEndian: top[x]))
                b += UInt64(UInt16(littleEndian: top[x + 1]))
                c += UInt64(UInt16(littleEndian: bottom[x]))
                d += UInt64(UInt16(littleEndian: bottom[x + 1]))
            }
            let n = UInt64((x1 - x0) / 2)
            for (i, part) in [a, b, c, d].enumerated() {
                sum[colors[i]] += part
                count[colors[i]] += n
            }
        }
        guard !count.contains(0) else { return nil }
        return (0..<3).map { Double(sum[$0]) / Double(count[$0]) }
    }

    private static func numbers(_ value: Any?) -> [Double] {
        if let list = value as? [NSNumber] { return list.map(\.doubleValue) }
        if let one = value as? NSNumber { return [one.doubleValue] }
        return []
    }

    /// What pure D65 white gives in red, green and blue, from the camera's own color matrix.
    static func neutral(_ dng: [String: Any]) -> [Double] {
        let first = numbers(dng[kCGImagePropertyDNGColorMatrix1 as String])
        let second = numbers(dng[kCGImagePropertyDNGColorMatrix2 as String])
        let firstIsDaylight = numbers(dng[kCGImagePropertyDNGCalibrationIlluminant1 as String]).first == 21
        let m = firstIsDaylight || second.count != 9 ? first : second
        guard m.count == 9 else { return [] }
        let white = [0.95047, 1.0, 1.08883]
        var out: [Double] = []
        for r in 0..<3 {
            let x: Double = m[r * 3] * white[0]
            let y: Double = m[r * 3 + 1] * white[1]
            let z: Double = m[r * 3 + 2] * white[2]
            out.append(x + y + z)
        }
        guard out.allSatisfy({ $0 > 0.05 }) else { return [] }
        let green = out[1]
        return out.map { $0 / green }
    }
}

extension ScreenMeterCamera: AVCapturePhotoCaptureDelegate, AVCaptureMetadataOutputObjectsDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error { return finish(.failure(error)) }
        guard photo.isRawPhoto, let buffer = photo.pixelBuffer, let rgb = Self.average(buffer) else {
            return finish(.failure(ScreenMeterError.message("The RAW picture couldn't be read.")))
        }
        let dng = photo.metadata[kCGImagePropertyDNGDictionary as String] as? [String: Any] ?? [:]
        let said = Self.numbers(dng[kCGImagePropertyDNGWhiteLevel as String]).first ?? 0
        let most = rgb.max() ?? 0
        let full = said > 0 && said >= most ? said : (most > 16383 ? 65535 : most > 4095 ? 16383 : 4095)
        finish(.success(ScreenMeterSample(rgb: rgb, full: full, neutral: Self.neutral(dng))))
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        if let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue { onCode?(text) }
    }
}

// MARK: - Model

@MainActor
final class ScreenMeterModel: ObservableObject {
    enum Phase: Equatable {
        case scanning, ready, measuring(Int, Int), done, failed(String)
    }

    @Published var phase: Phase = .scanning
    let camera = ScreenMeterCamera()
    private var link: ScreenMeterLink?
    private var work: Task<Void, Never>?

    func open(_ url: URL?) async {
        if let url { link = ScreenMeterLink(url.absoluteString) }
        camera.onCode = { [weak self] text in
            Task { @MainActor in self?.found(text) }
        }
        do {
            try await camera.start()
            if link != nil { phase = .ready }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func found(_ text: String) {
        guard phase == .scanning, let link = ScreenMeterLink(text) else { return }
        self.link = link
        phase = .ready
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    func scanAgain() {
        link = nil
        phase = .scanning
    }

    func measure() {
        guard let link, work == nil else { return }
        phase = .measuring(0, 19)
        UIApplication.shared.isIdleTimerDisabled = true
        work = Task {
            do {
                try await run(link)
                phase = .done
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                await link.stop()
                if !Task.isCancelled { phase = .failed((error as? URLError) != nil ? "The PC can't be reached. Both must be on the same Wi-Fi, and Windows Firewall must allow Grim PC Health." : error.localizedDescription) }
            }
            camera.unlock()
            UIApplication.shared.isIdleTimerDisabled = false
            work = nil
        }
    }

    private func run(_ link: ScreenMeterLink) async throws {
        try await Task.sleep(for: .seconds(2)) // the tap shakes the phone
        try await link.join(UIDevice.current.name)
        var neutral: [Double] = []
        var locked = false
        var waits = 0
        while true {
            try Task.checkCancellation()
            let next = try await link.next()
            if !next.error.isEmpty { throw ScreenMeterError.message(next.error) }
            if next.done { return }
            guard next.ready else {
                waits += 1
                if waits > 4 { throw ScreenMeterError.message("The PC isn't showing the patches. Keep its measuring window in front.") }
                continue
            }
            waits = 0
            var rgb: [Double]
            if !locked {
                neutral = try await camera.lockExposure().neutral
                locked = true
            }
            // Two pictures of each patch; averaging halves the noise in the dark ones.
            let a = try await camera.capture()
            let b = try await camera.capture()
            rgb = zip(a.rgb, b.rgb).map { ($0 + $1) / 2 }
            try await link.report(.init(index: next.index, rgb: rgb, neutral: neutral.count == 3 ? neutral : [0, 0, 0]))
            phase = .measuring(next.index + 1, next.patches)
        }
    }

    func close() {
        work?.cancel()
        camera.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }
}

// MARK: - View

private struct ScreenMeterPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class Layered: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    }

    func makeUIView(context: Context) -> Layered {
        let view = Layered()
        if let layer = view.layer as? AVCaptureVideoPreviewLayer {
            layer.session = session
            layer.videoGravity = .resizeAspectFill
        }
        return view
    }
    func updateUIView(_ view: Layered, context: Context) {}
}

struct ScreenMeterView: View {
    var url: URL? = nil
    var bottomInset: CGFloat = 0
    var onClose: (() -> Void)? = nil

    @StateObject private var model = ScreenMeterModel()

    var body: some View {
        ZStack(alignment: .bottom) {
            ScreenMeterPreview(session: model.camera.session)
                .ignoresSafeArea()
            aim
            panel
                .padding(.horizontal, 14)
                .padding(.bottom, bottomInset + 10)
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle("Screen Meter")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onClose {
                ToolbarItem(placement: .cancellationAction) { Button("Close", action: onClose) }
            }
        }
        .task { await model.open(url) }
        .onDisappear { model.close() }
    }

    /// The part of the picture that counts.
    private var aim: some View {
        GeometryReader { geo in
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.white.opacity(0.75), lineWidth: 2)
                .frame(width: geo.size.width * 0.45, height: geo.size.width * 0.45)
                .position(x: geo.size.width / 2, y: geo.size.height * 0.4)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch model.phase {
            case .scanning:
                title("Scan the code on the PC", "In Grim PC Health, open Screen and press Measure with the iPhone.")
            case .ready:
                title("Lean the phone on something", "A hand's width from the middle of the screen, straight at it. Dim the room, then don't touch anything for a minute.")
                main("Measure") { model.measure() }
            case .measuring(let step, let of):
                title(step == 0 ? "Setting the exposure" : "Patch \(step) of \(of)", "Don't move the phone or the lights.")
                ProgressView(value: Double(step), total: Double(max(of, 1))).tint(.white)
            case .done:
                title("Measured", "The result is on the PC now.")
                main("Measure another screen") { model.scanAgain() }
            case .failed(let why):
                title("Not measured", why)
                main("Try again") { model.scanAgain() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 18))
        .foregroundStyle(.white)
    }

    private func title(_ text: String, _ more: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text).font(.headline)
            Text(more).font(.subheadline).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func main(_ text: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(.black)
        }
    }
}
