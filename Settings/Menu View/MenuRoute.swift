//
//  LinkInspectorView.swift
//  Grim
//
//  Link Inspector: paste any URL and see what's really behind it before you
//  download or stream it.
//
//    • Follows the redirect chain hop by hop, LIVE (status, latency, Location)
//    • Final file name, size, content type, server, last-modified, HTTPS
//    • Whether the server supports byte ranges → "Multipart-ready" for ADM
//    • Per-hop response headers (tap a hop; text is selectable)
//    • Browse-as identity (Safari / Chrome / curl), custom Referer, timeout
//    • Copy final URL · Copy as cURL · Copy / Share report · Open in Safari
//
//  How it probes: every hop is a GET with `Range: bytes=0-0`, cancelled as soon
//  as headers arrive, so nothing is downloaded even when a server ignores Range.
//  A 206 + Content-Range gives the true size and proves resume support; a 200
//  means the server ignored the range. Redirects are NOT followed by URLSession
//  (delegate returns nil) so every hop is observed.
//
//  Visual language: warm paper / charcoal, ONE vermilion accent, shape lock
//  (capsule actions · 20 cards · 12 fields), native large-title nav bar.
//
//  Wire-up (MenuView.swift):
//      case .linkInspector:
//          LinkInspectorView(bottomInset: bottomInset)
//  Optional: `onSendToDownloader: { url in … }` adds "Send to Downloader".
//  Requires iOS 17.
//

import SwiftUI
import UIKit

// MARK: - Palette (semantic, adaptive)

enum LinkInspectorPalette {
    static let background    = dyn(0xF6F4EF, 0x12110F)
    static let surface       = dyn(0xFFFFFF, 0x1C1A17)
    static let line          = dyn(0xE4E0D8, 0x2E2B26)
    static let textPrimary   = dyn(0x1B1A17, 0xF3F0EA)
    static let textSecondary = dyn(0x6B675F, 0x9F9A90)
    static let accent        = dyn(0xDC4A22, 0xFF6A3D)
    static let accentOn      = dyn(0xFFFFFF, 0x1A0A03)
    static let danger        = dyn(0xC62F2F, 0xFF6B6B)
}

private typealias P = LinkInspectorPalette

private func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(uiColor: UIColor { trait in
        let hex = trait.userInterfaceStyle == .dark ? dark : light
        return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                       green: CGFloat((hex >> 8) & 0xFF) / 255,
                       blue: CGFloat(hex & 0xFF) / 255,
                       alpha: 1)
    })
}

// MARK: - Domain

enum LIIdentity: String, CaseIterable, Identifiable {
    case safari, chrome, curl
    var id: String { rawValue }
    var title: String {
        switch self {
        case .safari: return "Safari"
        case .chrome: return "Chrome"
        case .curl: return "curl"
        }
    }
    var userAgent: String {
        switch self {
        case .safari:
            return "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        case .chrome:
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"
        case .curl:
            return "curl/8.7.1"
        }
    }
}

struct LIHeader: Hashable {
    let name: String
    let value: String
}

struct LIHop: Identifiable, Equatable {
    let id = UUID()
    let index: Int
    let url: URL
    let status: Int
    let latencyMs: Int
    let headers: [LIHeader]
    /// Resolved redirect target, when this hop redirected.
    let location: URL?
}

struct LIReport: Equatable {
    var original: URL
    var finalURL: URL
    var status: Int
    var hops: [LIHop]
    var contentType: String?
    var size: Int64?
    var filename: String?
    var acceptsRanges: Bool
    var server: String?
    var lastModified: String?
    var totalMs: Int

    var redirectCount: Int { max(0, hops.count - 1) }
    var isSecure: Bool { finalURL.scheme?.lowercased() == "https" }
    var isSuccess: Bool { (200..<300).contains(status) }
    var isMultipartReady: Bool { isSuccess && acceptsRanges && size != nil }
}

enum LIError: LocalizedError {
    case notHTTP, loop, tooManyRedirects, unsupportedScheme

    var errorDescription: String? {
        switch self {
        case .notHTTP: return "The server didn’t answer with HTTP."
        case .loop: return "Redirect loop detected."
        case .tooManyRedirects: return "More than 10 redirects."
        case .unsupportedScheme: return "Redirected to a non-web address."
        }
    }

    static func describe(_ error: Error) -> String {
        guard let urlError = error as? URLError else { return error.localizedDescription }
        switch urlError.code {
        case .notConnectedToInternet: return "No internet connection."
        case .timedOut: return "The request timed out."
        case .cannotFindHost, .dnsLookupFailed: return "Host not found."
        case .cannotConnectToHost: return "Couldn’t connect to the host."
        case .secureConnectionFailed, .serverCertificateUntrusted,
             .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            return "TLS failure: the certificate or secure connection is invalid."
        default: return urlError.localizedDescription
        }
    }
}

enum LIParse {
    static func normalize(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        s = s.replacingOccurrences(of: " ", with: "%20")
        if !s.contains("://") { s = "https://" + s }
        guard let url = URL(string: s),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static func filename(disposition: String?, url: URL) -> String? {
        if let d = disposition {
            if let r = d.range(of: "filename*=", options: .caseInsensitive) {
                var v = String(d[r.upperBound...]).split(separator: ";").first.map(String.init) ?? ""
                v = v.trimmingCharacters(in: .whitespaces)
                if let q = v.range(of: "''") { v = String(v[q.upperBound...]) }
                if let decoded = v.removingPercentEncoding, !decoded.isEmpty { return decoded }
            }
            if let r = d.range(of: "filename=", options: .caseInsensitive) {
                var v = String(d[r.upperBound...]).split(separator: ";").first.map(String.init) ?? ""
                v = v.trimmingCharacters(in: CharacterSet(charactersIn: "\" ").union(.whitespaces))
                if !v.isEmpty { return v }
            }
        }
        let last = url.lastPathComponent
        guard !last.isEmpty, last != "/" else { return nil }
        return last.removingPercentEncoding ?? last
    }

    static func shortStatus(_ code: Int) -> String {
        switch code {
        case 200: return "OK"
        case 206: return "PARTIAL"
        case 200..<300: return "OK"
        case 300..<400: return "REDIRECT"
        case 400: return "BAD REQ"
        case 401: return "AUTH"
        case 403: return "FORBIDDEN"
        case 404: return "NOT FOUND"
        case 429: return "RATE LIMIT"
        case 400..<500: return "CLIENT ERR"
        case 500..<600: return "SERVER ERR"
        default: return "HTTP"
        }
    }

    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    static func hostAndPath(_ url: URL) -> String {
        let host = url.host ?? ""
        var path = url.path
        if let q = url.query { path += "?" + q }
        return host + path
    }
}

/// Returning nil from the redirect callback makes URLSession hand us the 3xx itself.
private final class LINoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// MARK: - Model

@MainActor
final class LinkInspectorModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case running
        case done
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var hops: [LIHop] = []
    @Published private(set) var report: LIReport?
    private var task: Task<Void, Never>?
    private static let maxRedirects = 10

    var isRunning: Bool { phase == .running }

    func run(_ raw: String, identity: LIIdentity, referer: String, timeout: Double) {
        task?.cancel()
        hops = []
        report = nil

        guard let url = LIParse.normalize(raw) else {
            phase = .failed("That doesn’t look like a web address.")
            return
        }
        phase = .running

        let trimmedReferer = referer.trimmingCharacters(in: .whitespacesAndNewlines)
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.inspect(url,
                                       userAgent: identity.userAgent,
                                       referer: trimmedReferer.isEmpty ? nil : trimmedReferer,
                                       timeout: timeout)
            } catch is CancellationError {
                // Cancelled by Cancel, a new run, or leaving the screen.
            } catch let error as URLError where error.code == .cancelled {
                // Same.
            } catch {
                self.phase = .failed(LIError.describe(error))
            }
        }
    }

    func reset() {
        task?.cancel()
        task = nil
        hops = []
        report = nil
        phase = .idle
    }

    private func inspect(_ start: URL, userAgent: String, referer: String?, timeout: Double) async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let delegate = LINoRedirectDelegate()
        let began = Date()
        var current = start
        var seen = Set<URL>()

        for index in 0...Self.maxRedirects {
            try Task.checkCancellation()
            guard seen.insert(current).inserted else { throw LIError.loop }

            var request = URLRequest(url: current,
                                     cachePolicy: .reloadIgnoringLocalCacheData,
                                     timeoutInterval: timeout)
            request.httpMethod = "GET"
            request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            request.setValue("*/*", forHTTPHeaderField: "Accept")
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            if let referer { request.setValue(referer, forHTTPHeaderField: "Referer") }

            let t0 = Date()
            let (stream, response) = try await session.bytes(for: request, delegate: delegate)
            stream.task.cancel()                       // headers are all we need
            let ms = Int(Date().timeIntervalSince(t0) * 1000)

            guard let http = response as? HTTPURLResponse else { throw LIError.notHTTP }

            let headers = http.allHeaderFields
                .map { LIHeader(name: "\($0.key)", value: "\($0.value)") }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

            let location = http.value(forHTTPHeaderField: "Location")
                .flatMap { URL(string: $0, relativeTo: current)?.absoluteURL }
            let redirects = (300..<400).contains(http.statusCode) && location != nil

            hops.append(LIHop(index: index, url: current, status: http.statusCode,
                              latencyMs: ms, headers: headers,
                              location: redirects ? location : nil))

            if redirects, let next = location {
                guard let scheme = next.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
                    throw LIError.unsupportedScheme
                }
                current = next
                continue
            }

            // Final hop → build the report.
            let status = http.statusCode
            var size: Int64?
            if status == 206 {
                if let total = http.value(forHTTPHeaderField: "Content-Range")?
                    .split(separator: "/").last, let n = Int64(total) { size = n }
            } else if (200..<300).contains(status),
                      let length = http.value(forHTTPHeaderField: "Content-Length"),
                      let n = Int64(length) {
                size = n
            }
            let acceptRanges = (http.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased()

            report = LIReport(
                original: start,
                finalURL: current,
                status: status,
                hops: hops,
                contentType: http.value(forHTTPHeaderField: "Content-Type")?
                    .split(separator: ";").first
                    .map { String($0).trimmingCharacters(in: .whitespaces) },
                size: size,
                filename: LIParse.filename(disposition: http.value(forHTTPHeaderField: "Content-Disposition"),
                                           url: current),
                acceptsRanges: status == 206 || acceptRanges.contains("bytes"),
                server: http.value(forHTTPHeaderField: "Server"),
                lastModified: http.value(forHTTPHeaderField: "Last-Modified"),
                totalMs: Int(Date().timeIntervalSince(began) * 1000)
            )
            phase = .done
            return
        }
        throw LIError.tooManyRedirects
    }
}

// MARK: - Screen

struct LinkInspectorView: View {
    var bottomInset: CGFloat = 0
    /// Optional hook: adds "Send to Downloader" (e.g. hand the final URL to ADM).
    var onSendToDownloader: ((URL) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @StateObject private var model = LinkInspectorModel()

    @AppStorage("Inspector.identity") private var identityRaw = LIIdentity.safari.rawValue
    @AppStorage("Inspector.timeout") private var timeout = 15.0
    @AppStorage("Inspector.advancedOpen") private var advancedOpen = false

    @State private var input = ""
    @State private var referer = ""
    @State private var expanded: Set<UUID> = []
    @State private var toast: String?
    @State private var toastTask: Task<Void, Never>?
    @FocusState private var focus: Field?

    private enum Field { case url, referer }

    private var accent: Color { P.accent }
    private var identity: LIIdentity { LIIdentity(rawValue: identityRaw) ?? .safari }
    private var trimmed: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var spring: Animation? { reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.85) }

    // MARK: Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                readout
                urlField
                identityPicker
                advanced
                if let report = model.report { details(report) }
                chain
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(P.background.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { dock }
        .navigationTitle("Link Inspector")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { actionsMenu }
        }
        .overlay(alignment: .bottom) { toastView }
        .sensoryFeedback(.selection, trigger: identityRaw)
        .onChange(of: model.phase) { _, phase in
            switch phase {
            case .done:
                let ok = model.report?.isSuccess ?? false
                UINotificationFeedbackGenerator().notificationOccurred(ok ? .success : .warning)
            case .failed:
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            default: break
            }
        }
        .onDisappear {
            toastTask?.cancel()
            model.reset()
        }
    }

    // MARK: Readout

    private var ringColor: Color {
        switch model.phase {
        case .failed: return P.danger
        case .done:
            if let r = model.report, r.status >= 400 { return P.danger }
            return accent
        default: return accent
        }
    }

    private var ringReadout: (value: String, unit: String) {
        switch model.phase {
        case .idle: return ("–", "READY")
        case .running: return ("\(model.hops.count)", model.hops.count == 1 ? "HOP" : "HOPS")
        case .done:
            let status = model.report?.status ?? 0
            return ("\(status)", LIParse.shortStatus(status))
        case .failed: return ("!", "ERROR")
        }
    }

    private var readoutCopy: (eyebrow: String, title: String, detail: String) {
        switch model.phase {
        case .idle:
            return ("READY", "Paste a link to inspect",
                    "See redirects, size, type and whether it can be resumed.")
        case .running:
            let last = model.hops.last
            return ("INSPECTING", "Following redirects…",
                    last.map { "Hop \($0.index + 1) · \($0.url.host ?? "")" } ?? "Connecting…")
        case .done:
            guard let r = model.report else { return ("DONE", "", "") }
            var parts: [String] = []
            if let size = r.size { parts.append(LIParse.bytes(size)) }
            if let type = r.contentType { parts.append(type) }
            parts.append(r.redirectCount == 0 ? "no redirects"
                         : r.redirectCount == 1 ? "1 redirect" : "\(r.redirectCount) redirects")
            return (r.isSuccess ? "REACHABLE" : "ERROR RESPONSE",
                    r.filename ?? r.finalURL.host ?? "Link",
                    parts.joined(separator: " · "))
        case .failed(let message):
            return ("UNREACHABLE", "Couldn’t connect", message)
        }
    }

    private var ring: some View {
        let readout = ringReadout
        return ZStack {
            Circle().stroke(P.line, lineWidth: 10)

            switch model.phase {
            case .running:
                InspectorSpinnerArc(color: accent, animates: !reduceMotion)
            case .idle:
                EmptyView()
            default:
                Circle()
                    .trim(from: 0, to: model.phase == .done ? 1 : 0.08)
                    .stroke(ringColor, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }

            VStack(spacing: 0) {
                Text(readout.value)
                    .font(.system(.title, design: .monospaced, weight: .semibold))
                    .foregroundStyle(P.textPrimary)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(readout.unit)
                    .font(.system(.caption2, design: .monospaced, weight: .medium))
                    .tracking(1)
                    .foregroundStyle(P.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .padding(.horizontal, 16)
            .animation(reduceMotion ? nil : .default, value: readout.value)
        }
        .frame(width: 112, height: 112)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: model.phase)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Status")
        .accessibilityValue("\(readout.value) \(readout.unit.lowercased())")
    }

    private var readout: some View {
        let copy = readoutCopy
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 20))
        let failed: Bool = {
            if case .failed = model.phase { return true }
            return (model.report?.status ?? 0) >= 400
        }()

        return layout {
            ring
            VStack(alignment: .leading, spacing: 4) {
                Text(copy.eyebrow)
                    .font(.system(.caption, design: .monospaced, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(failed ? P.danger : accent)
                Text(copy.title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(P.textPrimary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(copy.detail)
                    .font(.subheadline)
                    .foregroundStyle(P.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(P.surface))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(P.line, lineWidth: 0.5))
        .animation(spring, value: model.phase)
    }

    // MARK: Inputs

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(P.textSecondary)
    }

    private func fieldChrome<Content: View>(focused: Bool, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(P.surface))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(focused ? accent : P.line, lineWidth: focused ? 1.5 : 0.5)
            )
            .animation(.easeOut(duration: 0.15), value: focused)
    }

    private var urlField: some View {
        VStack(alignment: .leading, spacing: 8) {
            fieldLabel("URL")

            fieldChrome(focused: focus == .url) {
                HStack(spacing: 12) {
                    Image(systemName: "link")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(focus == .url ? accent : P.textSecondary)

                    TextField("example.com/file.zip", text: $input)
                        .font(.body)
                        .foregroundStyle(P.textPrimary)
                        .focused($focus, equals: .url)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit(start)

                    if input.isEmpty {
                        PasteButton(payloadType: String.self) { strings in
                            guard let text = strings.first else { return }
                            input = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                        .labelStyle(.iconOnly)
                        .buttonBorderShape(.capsule)
                        .tint(accent)
                    } else {
                        Button {
                            withAnimation(.easeOut(duration: 0.15)) { input = "" }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(P.textSecondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, -14)
                        .accessibilityLabel("Clear URL")
                    }
                }
            }
            .animation(.easeOut(duration: 0.15), value: input.isEmpty)
        }
    }

    private var identityPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            fieldLabel("Browse as")
            Picker("Browse as", selection: Binding(get: { identity }, set: { identityRaw = $0.rawValue })) {
                ForEach(LIIdentity.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(model.isRunning)
        }
    }

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                withAnimation(spring) { advancedOpen.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("Advanced")
                        .font(.footnote.weight(.semibold))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(advancedOpen ? 90 : 0))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(P.textSecondary)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(advancedOpen ? "Expanded" : "Collapsed")

            if advancedOpen {
                VStack(alignment: .leading, spacing: 8) {
                    fieldLabel("Referer (optional)")
                    fieldChrome(focused: focus == .referer) {
                        TextField("https://site-that-hosts-the-link.com", text: $referer)
                            .font(.body)
                            .foregroundStyle(P.textPrimary)
                            .focused($focus, equals: .referer)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        fieldLabel("Timeout")
                        Spacer()
                        Text("\(Int(timeout))s")
                            .font(.system(.footnote, design: .monospaced, weight: .medium))
                            .foregroundStyle(P.textSecondary)
                            .contentTransition(.numericText(value: timeout))
                    }
                    Slider(value: $timeout, in: 5...60, step: 5)
                        .tint(accent)
                        .sensoryFeedback(.selection, trigger: timeout)
                        .accessibilityLabel("Timeout")
                }
                .transition(.opacity)
            }
        }
        .animation(spring, value: advancedOpen)
    }

    // MARK: Details card

    private struct Fact {
        var label: String
        var value: String
        var mono = false
        var badge: String? = nil
        var danger = false
    }

    private func facts(_ r: LIReport) -> [Fact] {
        var rows: [Fact] = []
        rows.append(Fact(label: "Status",
                         value: "\(r.status) \(HTTPURLResponse.localizedString(forStatusCode: r.status).capitalized)",
                         mono: true, danger: r.status >= 400))
        rows.append(Fact(label: "Size", value: r.size.map(LIParse.bytes) ?? "Unknown", mono: true))
        rows.append(Fact(label: "Type", value: r.contentType ?? "Unknown"))
        rows.append(Fact(label: "Resumable",
                         value: r.acceptsRanges ? "Yes · byte ranges" : "No",
                         badge: r.isMultipartReady ? "Multipart-ready" : nil))
        if let name = r.filename { rows.append(Fact(label: "File name", value: name)) }
        if let server = r.server { rows.append(Fact(label: "Server", value: server)) }
        if let modified = r.lastModified { rows.append(Fact(label: "Modified", value: modified)) }
        rows.append(Fact(label: "Security",
                         value: r.isSecure ? "HTTPS" : "Not encrypted",
                         danger: !r.isSecure))
        rows.append(Fact(label: "Total time", value: "\(r.totalMs) ms", mono: true))
        return rows
    }

    private func details(_ r: LIReport) -> some View {
        let rows = facts(r)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Details")
                .font(.title3.weight(.semibold))
                .foregroundStyle(P.textPrimary)

            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(row.label)
                            .font(.subheadline)
                            .foregroundStyle(P.textSecondary)
                        Spacer(minLength: 12)
                        HStack(spacing: 8) {
                            if let badge = row.badge {
                                Text(badge)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(accent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(accent.opacity(0.14)))
                            }
                            Text(row.value)
                                .font(row.mono
                                      ? Font.system(.subheadline, design: .monospaced, weight: .medium)
                                      : Font.subheadline.weight(.medium))
                                .foregroundStyle(row.danger ? P.danger : P.textPrimary)
                                .multilineTextAlignment(.trailing)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)

                    if index < rows.count - 1 {
                        Rectangle().fill(P.line).frame(height: 0.5).padding(.leading, 16)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(P.surface))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(P.line, lineWidth: 0.5))

            HStack(spacing: 8) {
                pill("Copy URL", symbol: "link") {
                    copy(r.finalURL.absoluteString, label: "Copied final URL")
                }
                pill("Copy cURL", symbol: "terminal") {
                    copy(curlCommand(r), label: "Copied cURL command")
                }
            }

            if let send = onSendToDownloader, r.isSuccess {
                pill("Send to Downloader", symbol: "arrow.down.circle", prominent: true) {
                    send(r.finalURL)
                }
            }
        }
        .transition(.opacity)
    }

    private func pill(_ title: String, symbol: String, prominent: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                Text(title).font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(prominent ? accent : P.textPrimary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Capsule().fill(prominent ? accent.opacity(0.12) : P.surface))
            .overlay(Capsule().strokeBorder(prominent ? accent.opacity(0.4) : P.line, lineWidth: 0.5))
        }
        .buttonStyle(InspectorPressStyle(scale: 0.97))
    }

    // MARK: Redirect chain (timeline)

    private var chain: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Redirect chain")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(P.textPrimary)
                Spacer()
                if !model.hops.isEmpty {
                    Text("\(model.hops.count) \(model.hops.count == 1 ? "hop" : "hops")")
                        .font(.system(.footnote, design: .monospaced, weight: .medium))
                        .foregroundStyle(P.textSecondary)
                        .contentTransition(.numericText())
                }
            }

            if model.hops.isEmpty {
                chainEmpty
            } else {
                timeline
            }
        }
        .animation(spring, value: model.hops.count)
    }

    @ViewBuilder
    private var chainEmpty: some View {
        switch model.phase {
        case .running:
            InspectorSkeletonRow(animates: !reduceMotion)
        case .failed:
            emptyState(symbol: "exclamationmark.triangle", title: "No response",
                       message: "Check the address and your connection, then try again.",
                       tint: P.danger)
        default:
            emptyState(symbol: "arrow.triangle.turn.up.right.diamond", title: "No link inspected yet",
                       message: "Every hop appears here live, with status, latency and headers.")
        }
    }

    private func emptyState(symbol: String, title: String, message: String, tint: Color? = nil) -> some View {
        let color = tint ?? accent
        return VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(color)
                .frame(width: 48, height: 48)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(color.opacity(0.12)))
            Text(title).font(.headline).foregroundStyle(P.textPrimary)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(P.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 24)
    }

    private var timeline: some View {
        let finalID = model.phase == .done ? model.hops.last?.id : nil
        return VStack(spacing: 12) {
            ForEach(model.hops) { hop in
                hopRow(hop, isFinal: hop.id == finalID)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .background(alignment: .topLeading) {
            Rectangle()
                .fill(P.line)
                .frame(width: 2)
                .padding(.leading, 5)
                .padding(.top, 24)
                .mask(
                    LinearGradient(stops: [.init(color: .black, location: 0),
                                           .init(color: .black, location: 0.8),
                                           .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                )
        }
    }

    private func statusChip(_ code: Int) -> some View {
        let isError = code >= 400
        let isRedirect = (300..<400).contains(code)
        let fg: Color = isError ? P.danger : (isRedirect ? P.textSecondary : accent)
        let bg: Color = isError ? P.danger.opacity(0.14) : (isRedirect ? P.line : accent.opacity(0.14))
        return Text("\(code)")
            .font(.system(.footnote, design: .monospaced, weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(bg))
    }

    private func hopRow(_ hop: LIHop, isFinal: Bool) -> some View {
        let open = expanded.contains(hop.id)
        return HStack(alignment: .top, spacing: 14) {
            InspectorNode(isLead: isFinal, accent: accent)
                .padding(.top, 18)

            VStack(alignment: .leading, spacing: 12) {
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(spring) {
                        if open { expanded.remove(hop.id) } else { expanded.insert(hop.id) }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            statusChip(hop.status)
                            Text(hop.url.host ?? hop.url.absoluteString)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(P.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text("\(hop.latencyMs) ms")
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(P.textSecondary)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(P.textSecondary)
                                .rotationEffect(.degrees(open ? 180 : 0))
                        }

                        let path = hop.url.path + (hop.url.query.map { "?" + $0 } ?? "")
                        if !path.isEmpty && path != "/" {
                            Text(path)
                                .font(.subheadline)
                                .foregroundStyle(P.textSecondary)
                                .lineLimit(open ? nil : 1)
                                .truncationMode(.middle)
                                .multilineTextAlignment(.leading)
                        }

                        if let location = hop.location {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "arrow.turn.down.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(accent)
                                    .padding(.top, 2)
                                Text(LIParse.hostAndPath(location))
                                    .font(.footnote)
                                    .foregroundStyle(P.textSecondary)
                                    .lineLimit(open ? nil : 1)
                                    .truncationMode(.middle)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(InspectorDimStyle())
                .accessibilityHint(open ? "Hides response headers" : "Shows response headers")

                if open {
                    VStack(alignment: .leading, spacing: 8) {
                        Rectangle().fill(P.line).frame(height: 0.5)
                        ForEach(hop.headers, id: \.self) { header in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(header.name)
                                    .font(.system(.caption, design: .monospaced, weight: .semibold))
                                    .foregroundStyle(P.textSecondary)
                                Text(header.value)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(P.textPrimary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(P.surface))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(P.line, lineWidth: 0.5))
            .contextMenu {
                Button { copy(hop.url.absoluteString, label: "Copied URL") } label: {
                    Label("Copy URL", systemImage: "link")
                }
                Button {
                    copy(hop.headers.map { "\($0.name): \($0.value)" }.joined(separator: "\n"),
                         label: "Copied headers")
                } label: {
                    Label("Copy Headers", systemImage: "list.bullet.rectangle")
                }
            }
        }
    }

    // MARK: Toolbar menu

    private var actionsMenu: some View {
        Menu {
            if let r = model.report {
                Button { copy(r.finalURL.absoluteString, label: "Copied final URL") } label: {
                    Label("Copy Final URL", systemImage: "link")
                }
                Button { copy(curlCommand(r), label: "Copied cURL command") } label: {
                    Label("Copy as cURL", systemImage: "terminal")
                }
                Button { copy(reportText(r), label: "Copied report") } label: {
                    Label("Copy Report", systemImage: "doc.on.doc")
                }
                Link(destination: r.finalURL) {
                    Label("Open in Safari", systemImage: "safari")
                }
                ShareLink(item: reportText(r)) {
                    Label("Share Report", systemImage: "square.and.arrow.up")
                }
                if let send = onSendToDownloader, r.isSuccess {
                    Button { send(r.finalURL) } label: {
                        Label("Send to Downloader", systemImage: "arrow.down.circle")
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .disabled(model.report == nil)
        .accessibilityLabel("Actions")
    }

    // MARK: Dock

    private var dock: some View {
        let running = model.isRunning
        return VStack(spacing: 0) {
            Button(action: running ? cancel : start) {
                HStack(spacing: 8) {
                    Image(systemName: running ? "xmark" : "scope")
                        .font(.system(size: 14, weight: .bold))
                    Text(running ? "Cancel" : "Inspect")
                        .font(.body.weight(.semibold))
                }
                .foregroundStyle(running ? P.textPrimary : P.accentOn)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Capsule().fill(running ? P.surface : accent))
                .overlay(Capsule().strokeBorder(P.line, lineWidth: running ? 0.5 : 0))
                .opacity(!running && trimmed.isEmpty ? 0.4 : 1)
            }
            .buttonStyle(InspectorPressStyle(scale: 0.97))
            .disabled(!running && trimmed.isEmpty)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: running)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Color.clear.frame(height: bottomInset)
        }
        .background {
            Rectangle()
                .fill(.bar)
                .overlay(alignment: .top) { Rectangle().fill(P.line).frame(height: 0.5) }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    // MARK: Toast

    @ViewBuilder
    private var toastView: some View {
        if let toast {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(accent)
                Text(toast).foregroundStyle(P.textPrimary)
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 16)
            .frame(height: 40)
            .background(Capsule().fill(P.surface))
            .overlay(Capsule().strokeBorder(P.line, lineWidth: 0.5))
            .padding(.bottom, 96 + bottomInset)
            .transition(.scale(scale: 0.95).combined(with: .opacity))
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: Actions

    private func start() {
        guard !trimmed.isEmpty, !model.isRunning else { return }
        focus = nil
        expanded = []
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        model.run(trimmed, identity: identity, referer: referer, timeout: timeout)
    }

    private func cancel() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        model.reset()
    }

    private func copy(_ text: String, label: String) {
        UIPasteboard.general.string = text
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        toastTask?.cancel()
        withAnimation(spring) { toast = label }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(spring) { toast = nil }
        }
    }

    private func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func curlCommand(_ r: LIReport) -> String {
        var parts = ["curl", "-L", "-A", shellQuote(identity.userAgent)]
        let ref = referer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ref.isEmpty { parts += ["-e", shellQuote(ref)] }
        if let name = r.filename { parts += ["-o", shellQuote(name)] }
        parts.append(shellQuote(r.original.absoluteString))
        return parts.joined(separator: " ")
    }

    private func reportText(_ r: LIReport) -> String {
        var lines = [
            "Link Inspector report",
            "URL: \(r.original.absoluteString)",
            "Final URL: \(r.finalURL.absoluteString)",
            "Status: \(r.status)",
            "Size: \(r.size.map(LIParse.bytes) ?? "unknown")",
            "Type: \(r.contentType ?? "unknown")",
            "Resumable: \(r.acceptsRanges ? "yes" : "no")",
            "Total time: \(r.totalMs) ms",
            "",
            "Redirect chain:"
        ]
        for hop in r.hops {
            lines.append("\(hop.index + 1). \(hop.status) \(hop.url.absoluteString) (\(hop.latencyMs) ms)")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Pieces

private struct InspectorNode: View {
    let isLead: Bool
    let accent: Color

    var body: some View {
        Circle()
            .fill(isLead ? accent : P.background)
            .overlay(Circle().strokeBorder(isLead ? accent : P.line, lineWidth: 2))
            .frame(width: 12, height: 12)
            .overlay {
                if isLead { Circle().fill(accent.opacity(0.18)).frame(width: 24, height: 24) }
            }
            .accessibilityHidden(true)
    }
}

/// Indeterminate arc for the ring while hops are still arriving.
private struct InspectorSpinnerArc: View {
    let color: Color
    let animates: Bool
    @State private var spin = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.28)
            .stroke(color, style: StrokeStyle(lineWidth: 10, lineCap: .round))
            .rotationEffect(.degrees(spin ? 270 : -90))
            .onAppear {
                guard animates else { return }
                withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) { spin = true }
            }
    }
}

/// Placeholder shaped like a hop row while the first response is pending.
private struct InspectorSkeletonRow: View {
    let animates: Bool
    @State private var dim = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            InspectorNode(isLead: false, accent: P.line).padding(.top, 18)
            VStack(alignment: .leading, spacing: 8) {
                Capsule().fill(P.line).frame(width: 170, height: 12)
                Capsule().fill(P.line).frame(width: 110, height: 10)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(P.surface))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(P.line, lineWidth: 0.5))
        }
        .opacity(dim ? 0.5 : 1)
        .onAppear {
            guard animates else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true }
        }
        .accessibilityLabel("Loading")
    }
}

/// Press feedback lands on press-in, ~120 ms ease-out.
private struct InspectorPressStyle: ButtonStyle {
    var scale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// For in-card tap targets: dims instead of scaling.
private struct InspectorDimStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Preview

#Preview("Light") {
    NavigationStack { LinkInspectorView() }
}

#Preview("Dark") {
    NavigationStack { LinkInspectorView() }
        .preferredColorScheme(.dark)
}
