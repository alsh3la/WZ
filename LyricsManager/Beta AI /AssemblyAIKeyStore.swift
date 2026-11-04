//
//  AssemblyAIKeyStore.swift
//  Grim
//
//  Created by rs on 01/11/2026.
//


//
//  AssemblyAIAccount.swift
//  Engine + View for AssemblyAI account management
//  (API key, key validation, transcript logs, dashboard links).
//
//  Docs: https://www.assemblyai.com/docs/account-management
//

import SwiftUI
import Security

private func tr(_ lang: AppLanguage, _ en: String, _ ar: String) -> String {
    lang == .ar ? ar : en
}

// MARK: - Keychain store

enum AssemblyAIKeyStore {
    private static let service = "AssemblyAI"
    private static let account = "apiKey"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    static func load() -> String? {
        var q = baseQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data,
              let s = String(data: data, encoding: .utf8),
              !s.isEmpty else { return nil }
        return s
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        delete()
        var q = baseQuery
        q[kSecValueData as String] = Data(key.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}

// MARK: - Models

struct AssemblyAITranscriptInfo: Identifiable, Decodable, Equatable {
    let id: String
    let status: String
    let created: String?
    let completed: String?
    let audioURL: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case id, status, created, completed, error
        case audioURL = "audio_url"
    }

    var createdDate: Date? { AssemblyAIDate.parse(created) }
}

private struct AssemblyAIListResponse: Decodable {
    let transcripts: [AssemblyAITranscriptInfo]
}

enum AssemblyAIDate {
    static func parse(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

enum AssemblyAIError: LocalizedError {
    case noKey
    case invalidKey
    case http(Int, String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .noKey:             return "No API key saved."
        case .invalidKey:        return "API key was rejected (401)."
        case .http(let c, let m): return "HTTP \(c)\(m.isEmpty ? "" : ": \(m)")"
        case .network(let m):    return m
        }
    }
}

// MARK: - Engine

final class AssemblyAIEngine {
    static let shared = AssemblyAIEngine()

    private let base = URL(string: "https://api.assemblyai.com/v2")!
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    var savedKey: String? { AssemblyAIKeyStore.load() }

    // MARK: Requests

    private func makeRequest(path: String,
                             method: String = "GET",
                             query: [URLQueryItem] = [],
                             key: String) -> URLRequest {
        var comps = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.timeoutInterval = 30
        req.setValue(key, forHTTPHeaderField: "Authorization")
        return req
    }

    private func send(_ req: URLRequest) async throws -> Data {
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw AssemblyAIError.network("Invalid response")
            }
            switch http.statusCode {
            case 200..<300: return data
            case 401:       throw AssemblyAIError.invalidKey
            default:
                let body = String(data: data, encoding: .utf8) ?? ""
                throw AssemblyAIError.http(http.statusCode, String(body.prefix(200)))
            }
        } catch let e as AssemblyAIError {
            throw e
        } catch is CancellationError {
            throw CancellationError()
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError()
        } catch {
            throw AssemblyAIError.network(error.localizedDescription)
        }
    }

    // MARK: API

    /// Throws `.invalidKey` if the key is rejected.
    func validate(key: String) async throws {
        let req = makeRequest(path: "transcript",
                              query: [URLQueryItem(name: "limit", value: "1")],
                              key: key)
        _ = try await send(req)
    }

    /// Recent transcripts for the project the saved key belongs to.
    func listTranscripts(limit: Int = 20, status: String? = nil) async throws -> [AssemblyAITranscriptInfo] {
        guard let key = savedKey else { throw AssemblyAIError.noKey }
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        if let status { q.append(URLQueryItem(name: "status", value: status)) }
        let data = try await send(makeRequest(path: "transcript", query: q, key: key))
        return try JSONDecoder().decode(AssemblyAIListResponse.self, from: data).transcripts
    }

    // MARK: Transcription (upload -> submit -> poll -> words -> lines)

    private struct UploadResponse: Decodable {
        let uploadURL: String
        enum CodingKeys: String, CodingKey { case uploadURL = "upload_url" }
    }

    private struct SubmitResponse: Decodable { let id: String }

    private struct WordDTO: Decodable {
        let text: String
        let start: Double   // ms
        let end: Double     // ms
    }

    private struct TranscriptDTO: Decodable {
        let id: String
        let status: String
        let error: String?
        let words: [WordDTO]?
    }

    /// App locale id -> AssemblyAI language code.
    static func languageCode(for localeID: String) -> String {
        switch localeID {
        case "en-US": return "en_us"
        case "en-GB": return "en_uk"
        default:      return String(localeID.prefix(2)).lowercased()
        }
    }

    /// Universal-3 Pro covers a handful of languages; everything else uses Universal-2.
    private static func speechModels(for code: String) -> [String] {
        let u3: Set<String> = ["en", "en_us", "en_uk", "en_au", "es", "fr", "de", "it", "pt"]
        return u3.contains(code) ? ["universal-3-pro", "universal-2"] : ["universal-2"]
    }

    func transcribe(
        url: URL,
        localeID: String,
        deleteAfter: Bool,
        onStage: @escaping @Sendable (TranscribeStage) -> Void
    ) async throws -> [TranscribedLine] {
        guard let key = savedKey else { throw TranscribeError.noAPIKey }

        do {
            // 1. Upload
            onStage(.uploading)
            var up = makeRequest(path: "upload", method: "POST", key: key)
            up.timeoutInterval = 900
            up.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            let (upData, upResp) = try await session.upload(for: up, fromFile: url)
            try Self.check(upResp, upData)
            let uploadURL = try JSONDecoder().decode(UploadResponse.self, from: upData).uploadURL

            // 2. Submit
            onStage(.cloudProcessing)
            let code = Self.languageCode(for: localeID)
            var sub = makeRequest(path: "transcript", method: "POST", key: key)
            sub.setValue("application/json", forHTTPHeaderField: "Content-Type")
            sub.httpBody = try JSONSerialization.data(withJSONObject: [
                "audio_url": uploadURL,
                "language_code": code,
                "speech_models": Self.speechModels(for: code),
                "punctuate": true,
                "format_text": true
            ] as [String: Any])
            let subData = try await send(sub)
            let id = try JSONDecoder().decode(SubmitResponse.self, from: subData).id

            // 3. Poll
            let words: [WordDTO]
            do {
                words = try await poll(id: id, key: key)
            } catch {
                // Cancelled / failed: don't leave audio-derived data behind.
                Task { try? await self.deleteTranscript(id: id) }
                throw error
            }

            if deleteAfter { Task { try? await self.deleteTranscript(id: id) } }

            let mapped = words.compactMap { w -> LyricsTranscriber.Word? in
                let t = w.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return nil }
                return LyricsTranscriber.Word(text: t, start: w.start / 1000, end: w.end / 1000)
            }
            return LyricsTranscriber.group(mapped)
        } catch let e as AssemblyAIError {
            switch e {
            case .invalidKey: throw TranscribeError.cloud("AssemblyAI rejected the API key")
            default:          throw TranscribeError.cloud(e.localizedDescription)
            }
        }
    }

    private func poll(id: String, key: String) async throws -> [WordDTO] {
        let started = Date()
        while true {
            try Task.checkCancellation()
            if Date().timeIntervalSince(started) > 30 * 60 {
                throw TranscribeError.cloud("AssemblyAI timed out")
            }
            let data = try await send(makeRequest(path: "transcript/\(id)", key: key))
            let t = try JSONDecoder().decode(TranscriptDTO.self, from: data)
            switch t.status {
            case "completed": return t.words ?? []
            case "error":     throw TranscribeError.cloud(t.error ?? "AssemblyAI transcription failed")
            default:          try await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    private static func check(_ resp: URLResponse, _ data: Data) throws {
        guard let http = resp as? HTTPURLResponse else { throw AssemblyAIError.network("Invalid response") }
        switch http.statusCode {
        case 200..<300: return
        case 401:       throw AssemblyAIError.invalidKey
        default:
            let body = String(data: data, encoding: .utf8) ?? ""
            throw AssemblyAIError.http(http.statusCode, String(body.prefix(200)))
        }
    }

    /// Deletes the transcript data on AssemblyAI's side.
    func deleteTranscript(id: String) async throws {
        guard let key = savedKey else { throw AssemblyAIError.noKey }
        _ = try await send(makeRequest(path: "transcript/\(id)", method: "DELETE", key: key))
    }
}

// MARK: - View model

@MainActor
final class AssemblyAIAccountModel: ObservableObject {
    enum KeyState: Equatable {
        case none, unchecked, checking, valid, invalid
        case failed(String)
    }

    @Published var keyInput = ""
    @Published private(set) var savedKey: String?
    @Published private(set) var keyState: KeyState
    @Published private(set) var transcripts: [AssemblyAITranscriptInfo] = []
    @Published private(set) var loading = false
    @Published var message = ""

    private let engine = AssemblyAIEngine.shared

    init() {
        let k = AssemblyAIKeyStore.load()
        savedKey = k
        keyState = k == nil ? .none : .unchecked
    }

    var maskedKey: String {
        guard let k = savedKey else { return "" }
        return "••••••••" + k.suffix(4)
    }

    func saveAndValidate() async {
        let typed = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = typed.isEmpty ? (savedKey ?? "") : typed
        guard !candidate.isEmpty else { return }

        keyState = .checking
        message = ""
        do {
            try await engine.validate(key: candidate)
            if candidate != savedKey {
                AssemblyAIKeyStore.save(candidate)
                savedKey = candidate
            }
            keyInput = ""
            keyState = .valid
            await refresh()
        } catch AssemblyAIError.invalidKey {
            keyState = .invalid
        } catch {
            keyState = .failed(error.localizedDescription)
        }
    }

    func removeKey() {
        AssemblyAIKeyStore.delete()
        savedKey = nil
        keyInput = ""
        transcripts = []
        keyState = .none
        message = ""
    }

    func refresh() async {
        guard savedKey != nil else { return }
        loading = true
        defer { loading = false }
        do {
            transcripts = try await engine.listTranscripts(limit: 20)
            message = ""
        } catch AssemblyAIError.invalidKey {
            keyState = .invalid
        } catch {
            message = error.localizedDescription
        }
    }

    func delete(_ t: AssemblyAITranscriptInfo) async {
        do {
            try await engine.deleteTranscript(id: t.id)
            transcripts.removeAll { $0.id == t.id }
        } catch {
            message = error.localizedDescription
        }
    }
}

// MARK: - View

struct AssemblyAIAccountView: View {
    let language: AppLanguage

    @Environment(\.dismiss) private var dismiss
    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var themeManager = AccentThemeManager.shared
    @StateObject private var model = AssemblyAIAccountModel()

    private var theme: AccentTheme { themeManager.current }

    private static let dashboardURL = URL(string: "https://www.assemblyai.com/dashboard/home")!
    private static let docsURL = URL(string: "https://www.assemblyai.com/docs/account-management")!

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: tokens.spacing.sectionSpacing) {
                    Text(tr(language,
                            "Manage your AssemblyAI API key and review recent transcripts. Billing, usage, rate limits and members live in the dashboard.",
                            "أدِر مفتاح AssemblyAI وراجع آخر التفريغات. الفوترة والاستخدام والحدود والأعضاء متاحة في لوحة التحكم"))
                        .font(tokens.typography.subtitle)
                        .foregroundColor(tokens.colors.textSecondary)
                        .padding(.horizontal, 4)

                    keySection
                    if model.savedKey != nil { transcriptsSection }
                    linksSection
                }
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("AssemblyAI")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(tr(language, "Done", "تم")) { dismiss() }
                        .foregroundColor(theme.accent)
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(theme.accent)
        .task { if model.savedKey != nil { await model.refresh() } }
    }

    // MARK: API key

    private var keySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr(language, "API KEY", "مفتاح API")).menuSectionHeaderStyle()

            MenuGroupedSection {
                VStack(alignment: .leading, spacing: 12) {
                    if model.savedKey != nil {
                        HStack {
                            Text(model.maskedKey)
                                .font(.system(.body, design: .monospaced))
                            Spacer()
                            keyStatusBadge
                        }
                    }

                    SecureField(
                        tr(language,
                           model.savedKey == nil ? "Paste API key" : "Paste a new key to replace",
                           model.savedKey == nil ? "ألصق المفتاح" : "ألصق مفتاحًا جديدًا للاستبدال"),
                        text: $model.keyInput
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(10)
                    .background(Color.white.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    HStack(spacing: 10) {
                        Button {
                            Task { await model.saveAndValidate() }
                        } label: {
                            HStack(spacing: 6) {
                                if model.keyState == .checking { ProgressView().controlSize(.small) }
                                Text(model.savedKey != nil && model.keyInput.isEmpty
                                     ? tr(language, "Validate", "تحقق")
                                     : tr(language, "Save & Validate", "حفظ وتحقق"))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(theme.accent)
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .disabled(model.keyState == .checking
                                  || (model.savedKey == nil && model.keyInput.trimmingCharacters(in: .whitespaces).isEmpty))

                        if model.savedKey != nil {
                            Button(role: .destructive) {
                                model.removeKey()
                            } label: {
                                Text(tr(language, "Remove", "حذف"))
                                    .padding(.vertical, 10)
                                    .padding(.horizontal, 14)
                            }
                        }
                    }

                    if case .failed(let msg) = model.keyState {
                        Text(msg).font(.footnote).foregroundColor(.red)
                    }
                }
                .padding(14)
            }
        }
    }

    @ViewBuilder
    private var keyStatusBadge: some View {
        switch model.keyState {
        case .valid:
            Label(tr(language, "Valid", "صالح"), systemImage: "checkmark.seal.fill")
                .font(.footnote).foregroundColor(.green)
        case .invalid:
            Label(tr(language, "Rejected", "مرفوض"), systemImage: "xmark.seal.fill")
                .font(.footnote).foregroundColor(.red)
        case .checking:
            ProgressView().controlSize(.small)
        case .unchecked:
            Text(tr(language, "Not checked", "لم يُفحص"))
                .font(.footnote).foregroundColor(tokens.colors.textSecondary)
        case .none, .failed:
            EmptyView()
        }
    }

    // MARK: Transcripts

    private var transcriptsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(tr(language, "RECENT TRANSCRIPTS", "آخر التفريغات")).menuSectionHeaderStyle()
                Spacer()
                if model.loading {
                    ProgressView().controlSize(.small)
                } else {
                    Button { Task { await model.refresh() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .foregroundColor(theme.accent)
                }
            }

            MenuGroupedSection {
                VStack(spacing: 0) {
                    if model.transcripts.isEmpty {
                        Text(tr(language, "No transcripts in this project.", "لا توجد تفريغات في هذا المشروع"))
                            .font(.footnote)
                            .foregroundColor(tokens.colors.textSecondary)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(Array(model.transcripts.enumerated()), id: \.element.id) { idx, t in
                        if idx > 0 { Divider().opacity(0.3) }
                        transcriptRow(t)
                    }
                    if !model.message.isEmpty {
                        Text(model.message)
                            .font(.footnote).foregroundColor(.red)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    private func transcriptRow(_ t: AssemblyAITranscriptInfo) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(t.id.prefix(8) + "…")
                    .font(.system(.subheadline, design: .monospaced))
                HStack(spacing: 8) {
                    Text(t.status)
                        .font(.caption)
                        .foregroundColor(statusColor(t.status))
                    if let d = t.createdDate {
                        Text(d, style: .relative)
                            .font(.caption)
                            .foregroundColor(tokens.colors.textSecondary)
                    }
                }
                if let e = t.error, !e.isEmpty {
                    Text(e).font(.caption2).foregroundColor(.red).lineLimit(2)
                }
            }
            Spacer()
            Button(role: .destructive) {
                Task { await model.delete(t) }
            } label: {
                Image(systemName: "trash")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func statusColor(_ s: String) -> Color {
        switch s {
        case "completed": return .green
        case "error":     return .red
        default:          return .orange
        }
    }

    // MARK: Links

    private var linksSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr(language, "DASHBOARD", "لوحة التحكم")).menuSectionHeaderStyle()

            MenuGroupedSection {
                VStack(spacing: 0) {
                    linkRow(tr(language, "Open dashboard (usage, billing, keys)", "فتح لوحة التحكم (الاستخدام، الفوترة، المفاتيح)"),
                            url: Self.dashboardURL)
                    Divider().opacity(0.3)
                    linkRow(tr(language, "Account management docs", "وثائق إدارة الحساب"),
                            url: Self.docsURL)
                }
            }
        }
    }

    private func linkRow(_ title: String, url: URL) -> some View {
        Link(destination: url) {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.footnote)
                    .foregroundColor(tokens.colors.textSecondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .foregroundColor(theme.accent)
    }
}