//
//  TwitterAPI.swift
//  Models and networking client for TwitterAPI.io (https://twitterapi.io)
//
//  Defines the types referenced by TwitterViewController / TweetCell:
//  Tweet, TwitterAPIClient, TwitterAPIError.
//

import Foundation

// MARK: - Models

/// A single tweet, decoded from TwitterAPI.io's `/twitter/tweet/advanced_search`
/// response. Property names here match what TweetCell/TwitterViewController
/// already expect; CodingKeys map them to the real API field names.
struct Tweet: Codable {
    let id: String?
    let text: String?
    let createdAt: String?

    /// Maps from API's `likeCount`
    let favorites: Int?
    /// Maps from API's `retweetCount`
    let retweets: Int?
    /// Maps from API's `replyCount`
    let replies: Int?

    let author: TweetAuthor?

    enum CodingKeys: String, CodingKey {
        case id
        case text
        case createdAt
        case favorites = "likeCount"
        case retweets = "retweetCount"
        case replies = "replyCount"
        case author
    }
}

/// The tweet's author, decoded from TwitterAPI.io's `UserInfo` schema.
struct TweetAuthor: Codable {
    let userName: String?

    /// Maps from API's `name` (display name)
    let fullName: String?
    /// Maps from API's `profilePicture`
    let avatar: String?

    let isBlueVerified: Bool?
    let followers: Int?
    let following: Int?

    enum CodingKeys: String, CodingKey {
        case userName
        case fullName = "name"
        case avatar = "profilePicture"
        case isBlueVerified
        case followers
        case following
    }
}

/// Top-level response from `/twitter/tweet/advanced_search`,
/// `/twitter/user/last_tweets`, and `/twitter/user/tweet_timeline`
/// (all three share this shape).
struct TweetSearchResponse: Codable {
    let tweets: [Tweet]?
    let hasNextPage: Bool?
    let nextCursor: String?
    let status: String?
    let message: String?

    enum CodingKeys: String, CodingKey {
        case tweets
        case hasNextPage = "has_next_page"
        case nextCursor = "next_cursor"
        case status
        case message
    }
}

/// A user's full profile, decoded from TwitterAPI.io's `UserInfo` schema.
/// Kept separate from `TweetAuthor` (used inline on tweets) since the
/// profile screen needs richer fields (bio, join date, counts, etc).
struct UserProfile: Codable {
    let id: String?
    let userName: String?
    let name: String?
    let profilePicture: String?
    let coverPicture: String?
    let description: String?
    let location: String?
    let profileURL: String?
    let isBlueVerified: Bool?
    let verifiedType: String?
    let followers: Int?
    let following: Int?
    let statusesCount: Int?
    let mediaCount: Int?
    let favouritesCount: Int?
    let createdAt: String?
    let canDm: Bool?
    let unavailable: Bool?
    let unavailableReason: String?

    enum CodingKeys: String, CodingKey {
        case id
        case userName
        case name
        case profilePicture
        case coverPicture
        case description
        case location
        case profileURL = "url"
        case isBlueVerified
        case verifiedType
        case followers
        case following
        case statusesCount
        case mediaCount
        case favouritesCount
        case createdAt
        case canDm
        case unavailable
        case unavailableReason
    }
}

/// Top-level response from `/twitter/user/info`.
private struct UserInfoResponse: Codable {
    let data: UserProfile?
    let status: String?
    let msg: String?
}

/// Error payload TwitterAPI.io returns on non-200 responses.
private struct TwitterAPIErrorPayload: Codable {
    let error: Int?
    let message: String?
}

// MARK: - Errors

enum TwitterAPIError: Error, LocalizedError {
    case invalidURL
    case missingApiKey
    case missingUsername
    case requestFailed(statusCode: Int, message: String?)
    case decodingFailed(underlying: Error)
    case network(underlying: Error)
    case userNotFound

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Could not build a valid request URL."
        case .missingApiKey:
            return "No API key is configured."
        case .missingUsername:
            return "Enter a username first."
        case .requestFailed(let statusCode, let message):
            if let message = message, !message.isEmpty {
                return "Request failed (\(statusCode)): \(message)"
            }
            return "Request failed with status code \(statusCode)."
        case .decodingFailed:
            return "Couldn't parse the response from TwitterAPI.io."
        case .network(let underlying):
            return underlying.localizedDescription
        case .userNotFound:
            return "Couldn't find that user."
        }
    }
}

// MARK: - Client

/// Thin client for TwitterAPI.io's tweet search and user endpoints.
/// Docs: https://docs.twitterapi.io/api-reference
final class TwitterAPIClient {

    private let apiKey: String
    private let baseURL = "https://api.twitterapi.io"
    private let session: URLSession

    init(apiKey: String, session: URLSession = .shared) {
        self.apiKey = apiKey
        self.session = session
    }

    /// Searches tweets using TwitterAPI.io's advanced search endpoint.
    /// - Parameters:
    ///   - query: Advanced-search query string (e.g. "#Swift", "from:elonmusk AI").
    ///   - queryType: Either "Latest" or "Top".
    ///   - cursor: Pagination cursor; pass nil/"" for the first page.
    func searchTweets(query: String, queryType: String = "Latest", cursor: String? = nil) async throws -> TweetSearchResponse {
        var items = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "queryType", value: queryType)
        ]
        appendCursor(cursor, to: &items)
        return try await get("/twitter/tweet/advanced_search", queryItems: items)
    }

    /// Fetches a user's public profile by screen name.
    /// Docs: https://docs.twitterapi.io/api-reference/endpoint/get_user_by_username
    func getUserInfo(userName: String) async throws -> UserProfile {
        let trimmed = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TwitterAPIError.missingUsername }

        let response: UserInfoResponse = try await get(
            "/twitter/user/info",
            queryItems: [URLQueryItem(name: "userName", value: trimmed)]
        )
        guard let profile = response.data else {
            throw TwitterAPIError.userNotFound
        }
        return profile
    }

    /// Fetches a user's most recent tweets (paginated, ~20/page).
    /// Docs: https://docs.twitterapi.io/api-reference/endpoint/get_user_last_tweets
    func getUserLastTweets(userName: String, cursor: String? = nil, includeReplies: Bool = false) async throws -> TweetSearchResponse {
        let trimmed = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TwitterAPIError.missingUsername }

        var items = [
            URLQueryItem(name: "userName", value: trimmed),
            URLQueryItem(name: "includeReplies", value: includeReplies ? "true" : "false")
        ]
        appendCursor(cursor, to: &items)
        return try await get("/twitter/user/last_tweets", queryItems: items)
    }

    /// Fetches a user's profile timeline (as shown on their profile in the
    /// Twitter app). Unlike `last_tweets`, this endpoint only accepts a
    /// `userId`, so a `userName` is resolved via `getUserInfo` first.
    /// Docs: https://docs.twitterapi.io/api-reference/endpoint/get_user_timeline
    func getUserTimeline(userName: String, cursor: String? = nil, includeReplies: Bool = false) async throws -> TweetSearchResponse {
        let trimmed = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TwitterAPIError.missingUsername }

        let profile = try await getUserInfo(userName: trimmed)
        guard let userId = profile.id else {
            throw TwitterAPIError.userNotFound
        }

        var items = [
            URLQueryItem(name: "userId", value: userId),
            URLQueryItem(name: "includeReplies", value: includeReplies ? "true" : "false")
        ]
        appendCursor(cursor, to: &items)
        return try await get("/twitter/user/tweet_timeline", queryItems: items)
    }

    // MARK: - Private helpers

    private func appendCursor(_ cursor: String?, to items: inout [URLQueryItem]) {
        if let cursor = cursor, !cursor.isEmpty {
            items.append(URLQueryItem(name: "cursor", value: cursor))
        }
    }

    private func get<T: Decodable>(_ path: String, queryItems: [URLQueryItem]) async throws -> T {
        guard !apiKey.isEmpty else {
            throw TwitterAPIError.missingApiKey
        }

        var components = URLComponents(string: "\(baseURL)\(path)")
        components?.queryItems = queryItems

        guard let url = components?.url else {
            throw TwitterAPIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw TwitterAPIError.network(underlying: error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw TwitterAPIError.requestFailed(statusCode: -1, message: nil)
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let payload = try? JSONDecoder().decode(TwitterAPIErrorPayload.self, from: data)
            throw TwitterAPIError.requestFailed(statusCode: httpResponse.statusCode, message: payload?.message)
        }

        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw TwitterAPIError.decodingFailed(underlying: error)
        }
    }
}
