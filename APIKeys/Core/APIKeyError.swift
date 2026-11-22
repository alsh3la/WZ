//
//  APIKeyError.swift
//  Grim · API Keys
//

import Foundation

nonisolated enum APIKeyError: LocalizedError, Equatable, Sendable {
    case missing(APIProviderID)
    case unauthorized(APIProviderID, Int)
    case insecureURL
    case keychain(Int32)
    case notConfigured
    case passphraseMissing
    case passphraseTooShort
    case decryptFailed
    case signatureInvalid
    case schemaTooNew(Int)
    case corrupt(String)
    case olderThanCurrent
    case clockSkewed
    case noCredentials

    var errorDescription: String? {
        switch self {
        case .missing(let id):
            return "Add your \(APIProviderRegistry.name(id)) key in Settings › API Manager."
        case .unauthorized(let id, let status):
            return "\(APIProviderRegistry.name(id)) rejected the key (HTTP \(status)). Check it in Settings › API Manager."
        case .insecureURL:
            return "Refused to send an API key over a non-HTTPS connection."
        case .keychain(let status):
            return "Keychain error (\(status))."
        case .notConfigured:
            return "R2 sync isn't set up. Open Settings › API Manager › R2 Connection."
        case .passphraseMissing:
            return "Enter the sync passphrase in Settings › API Manager › R2 Connection."
        case .passphraseTooShort:
            return "Use a passphrase of at least 8 characters."
        case .decryptFailed:
            return "keys.json couldn't be opened. The passphrase is wrong or the file was changed."
        case .signatureInvalid:
            return "keys.json isn't signed by a trusted key. Nothing was changed."
        case .schemaTooNew(let v):
            return "keys.json uses a newer format (v\(v)). Update the app. Your current keys are kept."
        case .corrupt(let why):
            return "keys.json is damaged (\(why)). Your current keys are kept."
        case .olderThanCurrent:
            return "keys.json on R2 is older than the keys on this device. Use “Accept Older keys.json” in the sync log to apply it anyway."
        case .clockSkewed:
            return "Your device clock is off. Check Settings › General › Date & Time."
        case .noCredentials:
            return "Sign in to Cloudflare R2 (or add a read-only key in R2 Connection) to sync keys."
        }
    }
}
