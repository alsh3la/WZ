import Foundation

// MARK: - JSON coding

enum TraktCoding {
    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string) { return date }
            if let date = try? Date.ISO8601FormatStyle().parse(string) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unrecognized Trakt date format")
        }
        return decoder
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
        }
        return encoder
    }
}

// MARK: - Errors

enum TraktError: Error, LocalizedError, Equatable, Sendable {
    case notConfigured
    case notAuthenticated
    case sessionExpired
    case unauthorized
    case accountLocked
    case rateLimited(retryAfter: TimeInterval?)
    case http(status: Int)
    case invalidResponse
    case decoding(type: String)
    case authorizationFailed
    case authorizationCancelled
    case stateMismatch
    case accessDenied
    case codeExpired

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Trakt isn't configured. Add your Trakt client ID and redirect host."
        case .notAuthenticated: return "Trakt isn't connected."
        case .sessionExpired: return "Your Trakt session expired. Reconnect to continue."
        case .unauthorized: return "Trakt rejected the request. Reconnect your account."
        case .accountLocked: return "This Trakt account is locked. Contact Trakt support."
        case .rateLimited: return "Trakt is rate limiting requests. Try again shortly."
        case .http(let status): return "Trakt returned an error (HTTP \(status))."
        case .invalidResponse: return "Trakt sent an unexpected response."
        case .decoding(let type): return "Couldn't read Trakt data (\(type))."
        case .authorizationFailed: return "Trakt sign-in failed. Try again."
        case .authorizationCancelled: return "Sign-in was cancelled."
        case .stateMismatch: return "The sign-in response didn't match the request. Try again."
        case .accessDenied: return "Authorization was denied on Trakt."
        case .codeExpired: return "The code expired before it was entered. Try again."
        }
    }
}

// MARK: - OAuth models

struct TraktTokens: Codable, Equatable, Sendable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: Int
    let createdAt: Int
    let scope: String?
    let tokenType: String?

    var expirationDate: Date {
        Date(timeIntervalSince1970: TimeInterval(createdAt + expiresIn))
    }

    func needsRefresh(leeway: TimeInterval = 300, now: Date = Date()) -> Bool {
        now.addingTimeInterval(leeway) >= expirationDate
    }
}

// Prevent accidental token leakage through print/logging.
extension TraktTokens: CustomStringConvertible, CustomDebugStringConvertible {
    var description: String { "TraktTokens(<redacted>)" }
    var debugDescription: String { description }
}

/// Response of `oauth/device/code`: show `userCode`, send the user to `verificationUrl`, poll with `deviceCode`.
struct TraktDeviceCode: Decodable, Equatable, Sendable {
    let deviceCode: String
    let userCode: String
    let verificationUrl: String
    let expiresIn: Int
    let interval: Int
}

// MARK: - Account

struct TraktUser: Codable, Equatable, Sendable {
    struct Ids: Codable, Equatable, Sendable {
        let slug: String?
    }

    struct Images: Codable, Equatable, Sendable {
        struct Avatar: Codable, Equatable, Sendable {
            let full: String?
        }
        let avatar: Avatar?
    }

    let username: String
    let name: String?
    let isPrivate: Bool?
    let vip: Bool?
    let ids: Ids?
    let images: Images?

    enum CodingKeys: String, CodingKey {
        case username, name, vip, ids, images
        case isPrivate = "private"
    }

    var displayName: String {
        if let name, !name.isEmpty { return name }
        return username
    }

    var avatarURL: URL? {
        guard let string = images?.avatar?.full, !string.isEmpty else { return nil }
        return URL(string: string)
    }
}

// MARK: - Pagination

struct TraktPage<Item: Sendable>: Sendable {
    let items: [Item]
    let page: Int
    let pageCount: Int
    let itemCount: Int

    var hasNextPage: Bool { page < pageCount }
}
