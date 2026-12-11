import AuthenticationServices
import Foundation
import Observation
import UIKit

// MARK: - Unauthenticated OAuth calls (no client secret: PKCE only)

struct TraktAuthService: Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// Step 5 of PKCE: trade the authorization code plus the original verifier for tokens.
    func exchange(code: String, verifier: String) async throws -> TraktTokens {
        let (data, status) = try await post("oauth/token", body: [
            "code": code,
            "code_verifier": verifier,
            "redirect_uri": TraktConfig.redirectURI,
            "grant_type": "authorization_code"
        ])
        switch status {
        case 200: return try Self.decode(TraktTokens.self, from: data)
        case 400, 401: throw TraktError.authorizationFailed
        default: throw Self.error(forStatus: status)
        }
    }

    func refresh(refreshToken: String) async throws -> TraktTokens {
        let (data, status) = try await post("oauth/token", body: [
            "refresh_token": refreshToken,
            "redirect_uri": TraktConfig.redirectURI,
            "grant_type": "refresh_token"
        ])
        switch status {
        case 200: return try Self.decode(TraktTokens.self, from: data)
        case 400, 401: throw TraktError.sessionExpired   // refresh token invalid, used, or revoked
        default: throw Self.error(forStatus: status)
        }
    }

    func revoke(accessToken: String) async throws {
        let (_, status) = try await post("oauth/revoke", body: ["token": accessToken])
        guard status == 200 else { throw Self.error(forStatus: status) }
    }

    // MARK: Device code (no browser redirect, so it works where the grim:// callback can't)

    enum DevicePoll: Sendable {
        case pending
        case slowDown
        case tokens(TraktTokens)
    }

    func requestDeviceCode() async throws -> TraktDeviceCode {
        let (data, status) = try await post("oauth/device/code", body: [:])
        guard status == 200 else { throw Self.error(forStatus: status) }
        return try Self.decode(TraktDeviceCode.self, from: data)
    }

    /// One poll. Trakt answers 400 while the user hasn't approved yet.
    func pollDeviceToken(deviceCode: String) async throws -> DevicePoll {
        let (data, status) = try await post("oauth/device/token", body: ["code": deviceCode])
        switch status {
        case 200: return .tokens(try Self.decode(TraktTokens.self, from: data))
        case 400: return .pending
        case 429: return .slowDown
        case 404, 409: throw TraktError.authorizationFailed   // invalid or already-used code
        case 410: throw TraktError.codeExpired
        case 418: throw TraktError.accessDenied
        default: throw Self.error(forStatus: status)
        }
    }

    // MARK: Helpers

    private func post(_ path: String, body: [String: String]) async throws -> (Data, Int) {
        guard TraktConfig.isConfigured else { throw TraktError.notConfigured }
        var payload = body
        payload["client_id"] = TraktConfig.clientID

        var request = URLRequest(url: TraktConfig.baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.applyTraktHeaders(token: nil)
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw TraktError.invalidResponse }
        return (data, http.statusCode)
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try TraktCoding.makeDecoder().decode(type, from: data)
        } catch {
            throw TraktError.decoding(type: String(describing: type))
        }
    }

    private static func error(forStatus status: Int) -> TraktError {
        status == 429 ? .rateLimited(retryAfter: nil) : .http(status: status)
    }
}

// MARK: - Browser step (ASWebAuthenticationSession)

@MainActor
final class TraktWebAuthenticator: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    /// Opens `url` in the system auth browser and returns the `grim://` URL the redirect page bounces to.
    /// Throws `TraktError.authorizationCancelled` if the user dismisses the sheet.
    func authenticate(url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: TraktConfig.appCallbackScheme
            ) { [weak self] callbackURL, error in
                Task { @MainActor in self?.session = nil }
                if let callbackURL {
                    continuation.resume(returning: callbackURL)
                } else if let authError = error as? ASWebAuthenticationSessionError,
                          authError.code == .canceledLogin {
                    continuation.resume(throwing: TraktError.authorizationCancelled)
                } else {
                    continuation.resume(throwing: error ?? TraktError.invalidResponse)
                }
            }
            session.presentationContextProvider = self
            // Shares Safari cookies, so an already signed-in Trakt user only has to tap Authorize.
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() {
                self.session = nil
                continuation.resume(throwing: TraktError.invalidResponse)
            }
        }
    }

    func cancel() {
        session?.cancel()   // completion handler fires with .canceledLogin
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        }
    }
}

// MARK: - Token session (single-flight refresh)

actor TraktSession: TraktTokenProviding {
    private let store: TraktTokenStoring
    private let service: TraktAuthService
    private var tokens: TraktTokens?
    private var refreshTask: Task<TraktTokens, Error>?
    private var invalidationHandler: (@Sendable () async -> Void)?
    /// Bumped whenever the token set is replaced or cleared. A refresh that started before the bump
    /// must not write its result back (e.g. the user disconnected while it was in flight).
    private var generation = 0
    /// The Keychain read failed at launch (e.g. locked before first unlock): retried on next use
    /// instead of treating the account as signed out for the whole run.
    private var loadFailed = false

    init(store: TraktTokenStoring, service: TraktAuthService) {
        self.store = store
        self.service = service
        do {
            self.tokens = try store.load()
        } catch {
            self.tokens = nil
            self.loadFailed = true
        }
    }

    private func reloadIfNeeded() {
        guard tokens == nil, loadFailed else { return }
        do {
            tokens = try store.load()
            loadFailed = false
        } catch {
            // still unreadable; try again next time
        }
    }

    var isAuthenticated: Bool {
        reloadIfNeeded()
        return tokens != nil
    }

    func currentAccessToken() -> String? { tokens?.accessToken }

    func setInvalidationHandler(_ handler: @escaping @Sendable () async -> Void) {
        invalidationHandler = handler
    }

    func setTokens(_ newTokens: TraktTokens) throws {
        generation += 1
        refreshTask?.cancel()
        refreshTask = nil
        tokens = newTokens
        loadFailed = false
        try store.save(newTokens)
    }

    /// Clears memory first so the session is dead even if the Keychain delete fails.
    func clear() throws {
        generation += 1
        refreshTask?.cancel()
        refreshTask = nil
        tokens = nil
        loadFailed = false
        try store.clear()
    }

    func validAccessToken() async throws -> String {
        reloadIfNeeded()
        guard let current = tokens else { throw TraktError.notAuthenticated }
        guard current.needsRefresh() else { return current.accessToken }
        return try await refresh().accessToken
    }

    func refreshAfterUnauthorized(staleToken: String) async throws -> String {
        guard let current = tokens else { throw TraktError.notAuthenticated }
        // Another request already refreshed while this one was in flight.
        if current.accessToken != staleToken { return current.accessToken }
        return try await refresh().accessToken
    }

    /// Trakt refresh tokens are single use, so concurrent callers must share one in-flight refresh.
    private func refresh() async throws -> TraktTokens {
        if let inFlight = refreshTask { return try await inFlight.value }
        guard let current = tokens else { throw TraktError.notAuthenticated }

        let service = self.service
        let refreshToken = current.refreshToken
        let startedGeneration = generation
        let task = Task { try await service.refresh(refreshToken: refreshToken) }
        refreshTask = task
        defer { if generation == startedGeneration { refreshTask = nil } }

        do {
            let renewed = try await task.value
            // Disconnected or re-signed-in while this was in flight: drop the result.
            guard generation == startedGeneration else { throw TraktError.notAuthenticated }
            tokens = renewed
            try store.save(renewed)
            return renewed
        } catch TraktError.sessionExpired {
            guard generation == startedGeneration else { throw TraktError.notAuthenticated }
            refreshTask = nil
            generation += 1
            tokens = nil
            try? store.clear()
            await invalidationHandler?()
            throw TraktError.sessionExpired
        }
    }
}

// MARK: - UI-facing manager

@MainActor
@Observable
final class TraktAuthManager {
    enum State: Equatable {
        case signedOut
        case authorizing
        case signedIn
        case failed(message: String)
    }

    private(set) var state: State = .signedOut
    private(set) var user: TraktUser?

    /// Set while a code sign-in is waiting for the user to approve it on trakt.tv.
    private(set) var deviceCode: TraktDeviceCode?

    var isConnected: Bool { state == .signedIn }

    /// Shared with the sync/scrobble layers so they use the same session and retry policy.
    let api: TraktAPIClient

    private let session: TraktSession
    private let service: TraktAuthService
    @ObservationIgnored private let authenticator = TraktWebAuthenticator()
    @ObservationIgnored private var flowTask: Task<Void, Never>?

    init(session: TraktSession, service: TraktAuthService, api: TraktAPIClient) {
        self.session = session
        self.service = service
        self.api = api
    }

    static let shared: TraktAuthManager = {
        let service = TraktAuthService()
        let session = TraktSession(store: TraktKeychainManager(), service: service)
        let api = TraktAPIClient(tokenProvider: session)
        return TraktAuthManager(session: session, service: service, api: api)
    }()

    // MARK: Session

    /// Call once at launch. Restores the Keychain session and loads the profile.
    func restoreSession() async {
        await session.setInvalidationHandler { [weak self] in
            await self?.handleSessionInvalidated()
        }
        guard state == .signedOut, await session.isAuthenticated else { return }
        state = .signedIn
        await refreshProfile()
    }

    func refreshProfile() async {
        guard state == .signedIn else { return }
        do {
            user = try await api.fetchProfile()
        } catch {
            // A failed profile fetch doesn't change connection state; keep any cached profile.
            // A dead session is reported separately through the invalidation handler.
        }
    }

    // MARK: PKCE sign-in

    func connect() {
        guard state != .signedIn, state != .authorizing else { return }
        guard TraktConfig.isConfigured else {
            state = .failed(message: TraktError.notConfigured.errorDescription ?? "Trakt isn't configured.")
            return
        }
        flowTask?.cancel()
        state = .authorizing
        flowTask = Task { [weak self] in
            await self?.runAuthorization()
        }
    }

    // MARK: Device-code sign-in

    func connectWithCode() {
        guard state != .signedIn, state != .authorizing else { return }
        guard TraktConfig.isConfigured else {
            state = .failed(message: TraktError.notConfigured.errorDescription ?? "Trakt isn't configured.")
            return
        }
        flowTask?.cancel()
        state = .authorizing
        flowTask = Task { [weak self] in
            await self?.runDeviceAuthorization()
        }
    }

    /// Dismisses the browser sheet if it's open. No-op once signed in.
    func cancel() {
        authenticator.cancel()
        flowTask?.cancel()
        flowTask = nil
        deviceCode = nil
        switch state {
        case .authorizing, .failed: state = .signedOut
        case .signedOut, .signedIn: break
        }
    }

    func disconnect() async {
        authenticator.cancel()
        flowTask?.cancel()
        flowTask = nil
        let token = await session.currentAccessToken()

        var clearError: Error?
        do { try await session.clear() } catch { clearError = error }
        user = nil
        if let clearError {
            state = .failed(message: clearError.localizedDescription)
        } else {
            state = .signedOut
        }

        // Best-effort server-side revoke; local credentials are already gone.
        if let token {
            _ = try? await service.revoke(accessToken: token)
        }
    }

    // MARK: Private

    private func runAuthorization() async {
        do {
            // A fresh verifier and state per attempt; both are discarded when this function returns.
            let pkce = TraktPKCE()
            let expectedState = TraktPKCE.randomState()
            guard let url = TraktConfig.authorizationURL(codeChallenge: pkce.challenge, state: expectedState) else {
                throw TraktError.invalidResponse
            }

            let callback = try await authenticator.authenticate(url: url)
            try Task.checkCancellation()

            let code = try Self.authorizationCode(from: callback, expectedState: expectedState)
            let tokens = try await service.exchange(code: code, verifier: pkce.verifier)
            try Task.checkCancellation()

            try await session.setTokens(tokens)   // Keychain
            state = .signedIn
            flowTask = nil
            await refreshProfile()
        } catch TraktError.authorizationCancelled {
            flowTask = nil
            if state == .authorizing { state = .signedOut }
        } catch {
            if Task.isCancelled || error is CancellationError { return }
            if let urlError = error as? URLError, urlError.code == .cancelled { return }
            flowTask = nil
            state = .failed(message: error.localizedDescription)
        }
    }

    /// Consecutive 5xx answers tolerated while polling before the sign-in is reported as failed.
    private static let maxPollServerErrors = 5

    private func runDeviceAuthorization() async {
        defer { deviceCode = nil }
        do {
            let code = try await service.requestDeviceCode()
            deviceCode = code
            var interval = max(code.interval, 1)
            let deadline = Date().addingTimeInterval(TimeInterval(code.expiresIn))
            var serverErrors = 0

            while Date() < deadline {
                try await Task.sleep(for: .seconds(interval))
                try Task.checkCancellation()

                let result: TraktAuthService.DevicePoll
                do {
                    result = try await service.pollDeviceToken(deviceCode: code.deviceCode)
                } catch is URLError {
                    continue   // transient network error (or app was suspended): try again next tick
                } catch TraktError.http(let status) where status >= 500 {
                    // Trakt / Cloudflare hiccup (502, 520...): keep the code alive and try again.
                    serverErrors += 1
                    if serverErrors >= Self.maxPollServerErrors { throw TraktError.http(status: status) }
                    continue
                } catch TraktError.rateLimited {
                    interval += 1
                    continue
                }
                serverErrors = 0

                switch result {
                case .pending:
                    continue
                case .slowDown:
                    interval += 1
                case .tokens(let tokens):
                    try await session.setTokens(tokens)   // Keychain
                    state = .signedIn
                    flowTask = nil
                    await refreshProfile()
                    return
                }
            }
            throw TraktError.codeExpired
        } catch {
            if Task.isCancelled || error is CancellationError { return }
            flowTask = nil
            state = .failed(message: error.localizedDescription)
        }
    }

    /// Validates the redirect: no error, matching `state`, and a code present.
    private static func authorizationCode(from url: URL, expectedState: String) throws -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

        if let error = value("error") {
            throw error == "access_denied" ? TraktError.accessDenied : TraktError.authorizationFailed
        }
        guard value("state") == expectedState else { throw TraktError.stateMismatch }
        guard let code = value("code"), !code.isEmpty else { throw TraktError.authorizationFailed }
        return code
    }

    private func handleSessionInvalidated() {
        flowTask?.cancel()
        flowTask = nil
        user = nil
        state = .failed(message: TraktError.sessionExpired.errorDescription ?? "Your Trakt session expired.")
    }
}
