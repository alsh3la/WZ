import Foundation

/// Supplies access tokens to the API client. Implemented by `TraktSession`.
protocol TraktTokenProviding: Sendable {
    /// A non-expired access token, refreshing first if needed.
    func validAccessToken() async throws -> String
    /// Called after a 401. Refreshes unless another caller already replaced `staleToken`.
    func refreshAfterUnauthorized(staleToken: String) async throws -> String
}

struct TraktEndpoint: Sendable {
    enum Method: String, Sendable {
        case get = "GET"
        case post = "POST"
        case delete = "DELETE"
    }

    var method: Method
    var path: String
    var query: [URLQueryItem] = []
    var body: Data?
    var requiresAuth = true

    static func get(_ path: String, query: [URLQueryItem] = [], requiresAuth: Bool = true) -> TraktEndpoint {
        TraktEndpoint(method: .get, path: path, query: query, body: nil, requiresAuth: requiresAuth)
    }

    static func post<Body: Encodable>(_ path: String, body: Body, requiresAuth: Bool = true) throws -> TraktEndpoint {
        TraktEndpoint(method: .post, path: path, query: [],
                      body: try TraktCoding.makeEncoder().encode(body), requiresAuth: requiresAuth)
    }
}

struct TraktRetryPolicy: Sendable {
    var maxRetries = 3
    var baseDelay: TimeInterval = 1
    var maxDelay: TimeInterval = 30

    static let `default` = TraktRetryPolicy()

    func backoff(for attempt: Int) -> TimeInterval {
        min(maxDelay, baseDelay * pow(2, Double(attempt)))
    }
}

actor TraktAPIClient {
    private let tokenProvider: TraktTokenProviding
    private let session: URLSession
    private let retryPolicy: TraktRetryPolicy
    private let decoder = TraktCoding.makeDecoder()

    init(tokenProvider: TraktTokenProviding,
         session: URLSession = .shared,
         retryPolicy: TraktRetryPolicy = .default) {
        self.tokenProvider = tokenProvider
        self.session = session
        self.retryPolicy = retryPolicy
    }

    // MARK: Public API

    func send<T: Decodable & Sendable>(_ endpoint: TraktEndpoint, as type: T.Type = T.self) async throws -> T {
        let (data, _) = try await perform(endpoint)
        return try decode(T.self, from: data)
    }

    /// For endpoints whose response body is irrelevant (or empty).
    func sendIgnoringResponse(_ endpoint: TraktEndpoint) async throws {
        _ = try await perform(endpoint)
    }

    func sendPaged<T: Decodable & Sendable>(_ endpoint: TraktEndpoint,
                                            page: Int,
                                            limit: Int,
                                            as type: T.Type = T.self) async throws -> TraktPage<T> {
        var endpoint = endpoint
        endpoint.query.append(URLQueryItem(name: "page", value: String(page)))
        endpoint.query.append(URLQueryItem(name: "limit", value: String(limit)))

        let (data, response) = try await perform(endpoint)
        let items = try decode([T].self, from: data)
        return TraktPage(
            items: items,
            page: Self.intHeader("X-Pagination-Page", in: response) ?? page,
            pageCount: Self.intHeader("X-Pagination-Page-Count", in: response) ?? 1,
            itemCount: Self.intHeader("X-Pagination-Item-Count", in: response) ?? items.count
        )
    }

    func fetchAllPages<T: Decodable & Sendable>(_ endpoint: TraktEndpoint,
                                                limit: Int = 100,
                                                maxPages: Int = 100,
                                                as type: T.Type = T.self) async throws -> [T] {
        var all: [T] = []
        var page = 1
        while page <= maxPages {
            let result = try await sendPaged(endpoint, page: page, limit: limit, as: T.self)
            all.append(contentsOf: result.items)
            guard result.hasNextPage else { break }
            page += 1
        }
        return all
    }

    // MARK: Account

    func fetchProfile() async throws -> TraktUser {
        try await send(.get("users/me", query: [URLQueryItem(name: "extended", value: "full")]))
    }

    // MARK: Request pipeline

    private func perform(_ endpoint: TraktEndpoint) async throws -> (Data, HTTPURLResponse) {
        guard TraktConfig.isConfigured else { throw TraktError.notConfigured }

        var retries = 0
        var didRefresh = false

        while true {
            try Task.checkCancellation()

            var token: String?
            if endpoint.requiresAuth {
                token = try await tokenProvider.validAccessToken()
            }
            let request = try makeRequest(endpoint, token: token)

            let data: Data
            let http: HTTPURLResponse
            do {
                let (responseData, response) = try await session.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse else { throw TraktError.invalidResponse }
                data = responseData
                http = httpResponse
            } catch let error as URLError
                where Self.isTransient(error) && endpoint.method == .get && retries < retryPolicy.maxRetries {
                try await Task.sleep(for: .seconds(retryPolicy.backoff(for: retries)))
                retries += 1
                continue
            }

            switch http.statusCode {
            case 200..<300:
                return (data, http)

            case 401:
                guard let token, !didRefresh else { throw TraktError.unauthorized }
                didRefresh = true
                _ = try await tokenProvider.refreshAfterUnauthorized(staleToken: token)

            case 423:
                throw TraktError.accountLocked

            case 429:
                let retryAfter = Self.retryAfter(from: http)
                if let retryAfter, retryAfter > retryPolicy.maxDelay {
                    throw TraktError.rateLimited(retryAfter: retryAfter)
                }
                guard retries < retryPolicy.maxRetries else {
                    throw TraktError.rateLimited(retryAfter: retryAfter)
                }
                try await Task.sleep(for: .seconds(retryAfter ?? retryPolicy.backoff(for: retries)))
                retries += 1

            case 500, 502, 503, 504, 520, 521, 522:
                // Only GETs are retried; retrying a POST could duplicate a history/scrobble write.
                guard endpoint.method == .get, retries < retryPolicy.maxRetries else {
                    throw TraktError.http(status: http.statusCode)
                }
                try await Task.sleep(for: .seconds(retryPolicy.backoff(for: retries)))
                retries += 1

            default:
                throw TraktError.http(status: http.statusCode)
            }
        }
    }

    private func makeRequest(_ endpoint: TraktEndpoint, token: String?) throws -> URLRequest {
        var components = URLComponents(
            url: TraktConfig.baseURL.appendingPathComponent(endpoint.path),
            resolvingAgainstBaseURL: false
        )
        if !endpoint.query.isEmpty { components?.queryItems = endpoint.query }
        guard let url = components?.url else { throw TraktError.invalidResponse }

        var request = URLRequest(url: url)
        request.httpMethod = endpoint.method.rawValue
        request.timeoutInterval = 30
        request.applyTraktHeaders(token: token)
        request.httpBody = endpoint.body
        return request
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try decoder.decode(type, from: data)
        } catch {
            // Deliberately omit the payload from the error; it may contain account data.
            throw TraktError.decoding(type: String(describing: type))
        }
    }

    private static func isTransient(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost: return true
        default: return false
        }
    }

    private static func retryAfter(from response: HTTPURLResponse) -> TimeInterval? {
        response.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0) }
    }

    private static func intHeader(_ name: String, in response: HTTPURLResponse) -> Int? {
        response.value(forHTTPHeaderField: name).flatMap { Int($0) }
    }
}
