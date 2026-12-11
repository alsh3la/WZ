//
//  PasswordTransferError.swift
//  Grim
//
//  Created by rs on 15/10/2026.
//
//  (File name kept so the Xcode project reference still works. It holds PasswordTransfer.)
//
//  Export & import for the Password Manager (PasswordManager.swift).
//
//  • PasswordBackup        – encrypted backup file (.grimpw)
//      v2 (written now): PBKDF2-HMAC-SHA512, calibrated to about 1 second and never below
//         650,000 rounds, 32-byte salt, passphrase normalised (NFC) so it works across
//         keyboards; LZFSE-compressed payload padded to 4 KiB so the size doesn't reveal
//         the number of logins; AES-256-GCM with the whole header authenticated (AAD);
//         carries 2FA keys, backup codes, tags and history.
//      v1 (still read): PBKDF2-HMAC-SHA256, 200,000 rounds, AES-256-GCM.
//  • PasswordCSV           – plain CSV export / import (Chrome, Safari / Apple Passwords,
//                            Bitwarden, 1Password, LastPass, Firefox, Dashlane, Proton Pass)
//  • PasswordTransferView  – the sheet opened from the Password Manager's menu
//

import SwiftUI
import UIKit
import CryptoKit
import CommonCrypto
import UniformTypeIdentifiers

// MARK: - Errors

enum PasswordTransferError: LocalizedError {
    case unreadable
    case wrongPassphrase
    case encryptionFailed
    case noPasswordColumn
    case nothingToImport
    case unsupportedVersion(Int)
    case unsafeParameters
    case locked

    var errorDescription: String? {
        switch self {
        case .unreadable:        return "That file couldn't be read."
        case .wrongPassphrase:   return "Wrong passphrase, or the backup file is damaged."
        case .encryptionFailed:  return "The backup couldn't be created."
        case .noPasswordColumn:  return "No password column was found. The first row of a CSV file must list its column names."
        case .nothingToImport:   return "No logins were found in that file."
        case .unsupportedVersion(let v):
            return "This backup was made by a newer version of Grim (format \(v)). Update the app to open it."
        case .unsafeParameters:  return "This backup file has invalid encryption settings and wasn't opened."
        case .locked:            return "Unlock the Password Manager first."
        }
    }
}

// MARK: - Encrypted backup

enum PasswordBackup {
    static let fileExtension = "grimpw"
    static let currentVersion = 2
    private static let formatName = "grim-passwords"

    private static let v1Iterations = 200_000
    /// Floor for v2 (PBKDF2-HMAC-SHA512). OWASP's 2023 minimum is 210,000.
    private static let minimumIterations = 650_000
    private static let maximumIterations = 4_000_000
    /// What an imported file may ask for. Outside this range the file is refused: before,
    /// a huge value crashed the app (UInt32 conversion) or froze it.
    private static let acceptedIterations = 10_000...20_000_000
    private static let paddingBlock = 4096

    private struct Header: Decodable {
        var format: String
        var version: Int?
        var created: String?
    }

    private struct EnvelopeV1: Codable {
        var format: String
        var version: Int
        var kdf: String
        var iterations: Int
        var salt: String    // base64
        var data: String    // base64 of AES-GCM nonce + ciphertext + tag
    }

    private struct EnvelopeV2: Codable {
        var format = PasswordBackup.formatName
        var version = 2
        var kdf = "pbkdf2-sha512"
        var iterations: Int
        var salt: String        // base64, 32 bytes
        var cipher = "aes-256-gcm"
        var compression = "lzfse"
        var created: String     // ISO 8601
        var data: String        // base64 of AES-GCM nonce + ciphertext + tag

        /// Every header field is authenticated, so none can be changed without the passphrase.
        var associatedData: Data {
            Data([format, String(version), kdf, String(iterations), salt, cipher, compression, created]
                .joined(separator: "|").utf8)
        }
    }

    private struct Payload: Codable {
        var schema = 2
        var exportedAt: Date
        var entries: [PasswordEntry]
    }

    /// Shown before asking for the passphrase.
    struct Info {
        var version: Int
        var created: Date?
    }

    /// True when `data` looks like a backup made by `encrypt` (any version).
    static func isBackup(_ data: Data) -> Bool {
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else { return false }
        return header.format == formatName
    }

    static func info(_ data: Data) -> Info? {
        guard let header = try? JSONDecoder().decode(Header.self, from: data), header.format == formatName else { return nil }
        return Info(version: header.version ?? 1, created: header.created.flatMap { ISO8601DateFormatter().date(from: $0) })
    }

    // MARK: Encrypt (always v2)

    static func encrypt(_ entries: [PasswordEntry], passphrase: String) throws -> Data {
        let payload = Payload(exportedAt: Date(), entries: entries)
        let json = try JSONEncoder().encode(payload)
        guard let compressed = try? (json as NSData).compressed(using: .lzfse) as Data else {
            throw PasswordTransferError.encryptionFailed
        }
        let framed = PMBytes.frame(compressed, block: paddingBlock)

        let salt = PMBytes.random(32)
        let secret = normalized(passphrase)
        let iterations = calibratedIterations(passwordLength: secret.utf8.count, saltLength: salt.count)

        var envelope = EnvelopeV2(iterations: iterations,
                                  salt: salt.base64EncodedString(),
                                  created: ISO8601DateFormatter().string(from: Date()),
                                  data: "")
        guard let key = deriveKey(passphrase: secret, salt: salt, iterations: iterations,
                                  prf: CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512)),
              let sealed = try? AES.GCM.seal(framed, using: key, authenticating: envelope.associatedData),
              let combined = sealed.combined else {
            throw PasswordTransferError.encryptionFailed
        }
        envelope.data = combined.base64EncodedString()

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(envelope)
    }

    // MARK: Decrypt (v1 and v2)

    static func decrypt(_ file: Data, passphrase: String) throws -> [PasswordEntry] {
        guard let header = try? JSONDecoder().decode(Header.self, from: file), header.format == formatName else {
            throw PasswordTransferError.unreadable
        }
        switch header.version ?? 1 {
        case 1:  return try decryptV1(file, passphrase: passphrase)
        case 2:  return try decryptV2(file, passphrase: passphrase)
        case let v: throw PasswordTransferError.unsupportedVersion(v)
        }
    }

    private static func decryptV1(_ file: Data, passphrase: String) throws -> [PasswordEntry] {
        guard let env = try? JSONDecoder().decode(EnvelopeV1.self, from: file),
              let salt = Data(base64Encoded: env.salt), !salt.isEmpty,
              let combined = Data(base64Encoded: env.data),
              let box = try? AES.GCM.SealedBox(combined: combined) else {
            throw PasswordTransferError.unreadable
        }
        guard env.kdf == "pbkdf2-sha256", acceptedIterations.contains(env.iterations) else {
            throw PasswordTransferError.unsafeParameters
        }
        // v1 used the passphrase exactly as typed; also try its NFC form in case the
        // same characters were typed on a keyboard that composes them differently.
        var candidates = [passphrase]
        let nfc = normalized(passphrase)
        if nfc != passphrase { candidates.append(nfc) }

        for candidate in candidates {
            guard let key = deriveKey(passphrase: candidate, salt: salt, iterations: env.iterations,
                                      prf: CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256)),
                  let plain = try? AES.GCM.open(box, using: key) else { continue }
            guard let entries = try? JSONDecoder().decode([PasswordEntry].self, from: plain) else {
                throw PasswordTransferError.unreadable
            }
            return entries
        }
        throw PasswordTransferError.wrongPassphrase
    }

    private static func decryptV2(_ file: Data, passphrase: String) throws -> [PasswordEntry] {
        guard let env = try? JSONDecoder().decode(EnvelopeV2.self, from: file),
              let salt = Data(base64Encoded: env.salt),
              let combined = Data(base64Encoded: env.data),
              let box = try? AES.GCM.SealedBox(combined: combined) else {
            throw PasswordTransferError.unreadable
        }
        guard env.kdf == "pbkdf2-sha512", env.cipher == "aes-256-gcm",
              env.compression == "lzfse" || env.compression == "none",
              salt.count >= 16, acceptedIterations.contains(env.iterations) else {
            throw PasswordTransferError.unsafeParameters
        }
        guard let key = deriveKey(passphrase: normalized(passphrase), salt: salt, iterations: env.iterations,
                                  prf: CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512)),
              let framed = try? AES.GCM.open(box, using: key, authenticating: env.associatedData) else {
            throw PasswordTransferError.wrongPassphrase
        }
        guard let body = PMBytes.unframe(framed) else { throw PasswordTransferError.unreadable }
        let json: Data
        if env.compression == "lzfse" {
            guard let d = try? (body as NSData).decompressed(using: .lzfse) as Data else {
                throw PasswordTransferError.unreadable
            }
            json = d
        } else {
            json = body
        }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: json) else {
            throw PasswordTransferError.unreadable
        }
        return payload.entries
    }

    // MARK: Key derivation

    /// The same characters can be typed as different Unicode sequences ("é" vs "e" + accent).
    private static func normalized(_ passphrase: String) -> String {
        passphrase.precomposedStringWithCanonicalMapping
    }

    /// About one second on this device, never below the floor, capped so older phones
    /// can still open the file in reasonable time.
    private static func calibratedIterations(passwordLength: Int, saltLength: Int) -> Int {
        let measured = CCCalibratePBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                        max(passwordLength, 1), saltLength,
                                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512),
                                        32, 1000)
        return min(max(Int(measured), minimumIterations), maximumIterations)
    }

    private static func deriveKey(passphrase: String, salt: Data, iterations: Int,
                                  prf: CCPseudoRandomAlgorithm) -> SymmetricKey? {
        guard acceptedIterations.contains(iterations) else { return nil }
        var password = Array(passphrase.utf8CString)     // includes the trailing NUL
        var derived = [UInt8](repeating: 0, count: 32)
        defer {
            // Don't leave key material or the passphrase bytes behind in memory.
            PMBytes.wipe(&derived)
            password.withUnsafeMutableBytes { raw in
                if let base = raw.baseAddress { _ = memset_s(base, raw.count, 0, raw.count) }
            }
        }
        let status: Int32 = salt.withUnsafeBytes { saltRaw in
            derived.withUnsafeMutableBytes { outRaw in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    password, password.count - 1,
                    saltRaw.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    prf,
                    UInt32(iterations),
                    outRaw.bindMemory(to: UInt8.self).baseAddress, 32
                )
            }
        }
        guard status == Int32(kCCSuccess) else { return nil }
        return SymmetricKey(data: derived)
    }
}

// MARK: - CSV

enum PasswordCSV {
    static let header = ["name", "url", "username", "password", "note"]
    /// Extra columns (Bitwarden / 1Password style). Optional because some importers reject unknown columns.
    static let extraHeader = ["totp", "tags", "favorite"]

    // MARK: Export

    static func export(_ entries: [PasswordEntry], includeExtras: Bool = false) -> String {
        let sorted = entries.sorted {
            $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending
        }
        var lines = [(includeExtras ? header + extraHeader : header).joined(separator: ",")]
        for e in sorted {
            var fields = [e.title, e.website, e.username, e.password, e.notes]
            if includeExtras {
                fields += [e.totp?.uri ?? "", e.tags.joined(separator: ";"), e.isFavorite ? "1" : ""]
            }
            lines.append(fields.map(escape).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    private static func escape(_ s: String) -> String {
        guard s.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline })
                || s.hasPrefix(" ") || s.hasSuffix(" ") else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    // MARK: Import

    static func parse(_ data: Data) throws -> [PasswordEntry] {
        guard var text = decodeText(data) else { throw PasswordTransferError.unreadable }
        text = text.replacingOccurrences(of: "\u{FEFF}", with: "")

        let rows = parseRows(text, delimiter: detectDelimiter(text))
        guard let headerRow = rows.first else { throw PasswordTransferError.nothingToImport }
        let names = headerRow.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }

        /// The first option (in order of preference) that appears in the header.
        /// Before, the first *header column* that matched any option won, so a file with
        /// "email" before "username" imported the email.
        func column(_ options: [String]) -> Int? {
            for option in options {
                if let i = names.firstIndex(of: option) { return i }
            }
            return nil
        }
        guard let passwordCol = column(["password", "login_password", "pass", "passwort", "mot de passe"]) else {
            throw PasswordTransferError.noPasswordColumn
        }
        let titleCol = column(["name", "title", "account", "item name"])
        let urlCol = column(["url", "website", "login_uri", "web site", "origin", "urls", "login url"])
        let userCol = column(["username", "login_username", "user name", "user", "login", "email", "username1"])
        let noteCol = column(["note", "notes", "extra", "comments", "comment"])
        let totpCol = column(["totp", "login_totp", "otpauth", "otp", "otpsecret", "one-time password", "2fa"])
        let tagsCol = column(["tags", "tag", "grouping", "folder", "category", "group", "vault"])
        let favoriteCol = column(["favorite", "fav", "favourite", "starred"])
        let typeCol = column(["type"])

        func value(_ row: [String], _ col: Int?) -> String {
            guard let col, col < row.count else { return "" }
            return row[col].trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var entries: [PasswordEntry] = []
        for row in rows.dropFirst() {
            // Passwords are kept exactly as written (no trimming).
            guard passwordCol < row.count, !row[passwordCol].isEmpty else { continue }
            // Bitwarden exports cards, identities and notes in the same file.
            let type = value(row, typeCol).lowercased().replacingOccurrences(of: " ", with: "")
            if ["note", "securenote", "card", "creditcard", "identity", "alias"].contains(type) { continue }

            var entry = PasswordEntry()
            entry.password = row[passwordCol]
            // Bitwarden and Proton can list several URLs in one cell.
            entry.website = value(row, urlCol)
                .components(separatedBy: CharacterSet(charactersIn: ",\n"))
                .first?.trimmingCharacters(in: .whitespaces) ?? ""
            entry.username = value(row, userCol)
            if let noteCol, row.indices.contains(noteCol) { entry.notes = row[noteCol] }
            var title = value(row, titleCol)
            if title.isEmpty { title = PasswordAutofill.normalizedHost(entry.website) ?? "Untitled" }
            entry.title = title
            entry.totp = TOTPConfig(text: value(row, totpCol))
            entry.tags = PMTags.normalized(value(row, tagsCol)
                .components(separatedBy: CharacterSet(charactersIn: ",;|/")))
            entry.isFavorite = ["1", "true", "yes", "y", "x"].contains(value(row, favoriteCol).lowercased())
            entry.passwordChangedAt = entry.createdAt
            entries.append(entry)
        }
        guard !entries.isEmpty else { throw PasswordTransferError.nothingToImport }
        return entries
    }

    /// UTF-8, or UTF-16 with a byte-order mark (Excel "Unicode text"), or Windows Latin.
    private static func decodeText(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(2))
        if bytes == [0xFF, 0xFE] || bytes == [0xFE, 0xFF] {
            return String(data: data, encoding: .utf16)
        }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(data: data, encoding: .isoLatin1)
    }

    /// Comma, or semicolon / tab when the header uses those (European Excel).
    private static func detectDelimiter(_ text: String) -> Character {
        let firstLine = text.prefix { $0 != "\n" && $0 != "\r" && $0 != "\r\n" }
        let counts: [(Character, Int)] = [",", ";", "\t"].map { d in (d, firstLine.filter { $0 == d }.count) }
        return counts.max { $0.1 < $1.1 }.flatMap { $0.1 > 0 ? $0.0 : nil } ?? ","
    }

    /// RFC 4180 style: quoted fields, doubled quotes, delimiters and line breaks inside quotes.
    private static func parseRows(_ text: String, delimiter: Character) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false

        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(c)
                }
            } else if c == "\"" {
                inQuotes = true
            } else if c == delimiter {
                row.append(field)
                field = ""
            } else if c.isNewline {          // "\n", "\r" and "\r\n"
                row.append(field)
                field = ""
                if !(row.count == 1 && row[0].isEmpty) { rows.append(row) }
                row = []
            } else {
                field.append(c)
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }
}

// MARK: - UI

struct PasswordTransferView: View {
    @ObservedObject private var store = PasswordStore.shared
    @ObservedObject private var capture = PMScreenCapture.shared
    @Environment(\.dismiss) private var dismiss

    // Export
    @State private var passphrase = ""
    @State private var confirmPassphrase = ""
    @State private var showPassphrase = false
    @State private var isWorking = false
    @State private var backupURL: URL?
    @State private var csvURL: URL?
    @State private var confirmCSV = false
    @State private var csvExtras = false

    // Import
    @State private var showImporter = false
    @State private var pendingBackup: Data?
    @State private var pendingInfo = ""
    @State private var importPassphrase = ""
    @State private var passphraseError: String?
    @State private var showPassphrasePrompt = false
    @State private var isImporting = false
    @State private var pendingEntries: [PasswordEntry]?
    @State private var pendingSummary = ""
    @State private var showImportConfirm = false

    // Feedback
    @State private var resultMessage: String?
    @State private var errorMessage: String?

    private static let minimumPassphrase = 10

    private var passphraseStrength: PasswordStrength? {
        passphrase.isEmpty ? nil : PasswordStrength.evaluate(passphrase)
    }

    private var canCreateBackup: Bool {
        store.isUnlocked && !store.entries.isEmpty && !isWorking
            && passphrase.count >= Self.minimumPassphrase
            && passphrase == confirmPassphrase
            && (passphraseStrength?.level ?? .veryWeak) >= .fair
    }

    var body: some View {
        NavigationStack {
            Form {
                if !store.isUnlocked {
                    Section {
                        Label("Unlock the Password Manager first.", systemImage: "lock.fill")
                            .foregroundColor(.white.opacity(0.7))
                    }
                    .listRowBackground(PMStyle.card)
                } else {
                    summarySection
                }

                encryptedExportSection
                csvExportSection
                importSection
            }
            .pmFormStyle()
            .navigationTitle("Export & Import")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.data],
                          allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first { handleImport(url) }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
            .alert("Backup Passphrase", isPresented: $showPassphrasePrompt) {
                SecureField("Passphrase", text: $importPassphrase)
                Button("Open") { importBackup() }
                Button("Cancel", role: .cancel) {
                    pendingBackup = nil
                    importPassphrase = ""
                    passphraseError = nil
                }
            } message: {
                Text([passphraseError, pendingInfo, "Enter the passphrase you chose when you created this backup."]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n"))
            }
            .confirmationDialog("Import \(pendingEntries?.count ?? 0) login\(pendingEntries?.count == 1 ? "" : "s")?",
                                isPresented: $showImportConfirm, titleVisibility: .visible) {
                Button("Import") { applyPendingImport() }
                Button("Cancel", role: .cancel) { pendingEntries = nil }
            } message: {
                Text(pendingSummary)
            }
            .alert("Import Complete", isPresented: Binding(
                get: { resultMessage != nil },
                set: { if !$0 { resultMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(resultMessage ?? "")
            }
            .alert("Something Went Wrong", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .confirmationDialog("Export as plain text?", isPresented: $confirmCSV, titleVisibility: .visible) {
                Button("Export CSV", role: .destructive) { exportCSV() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The CSV file is not encrypted. Anyone who gets the file can read every password. Delete it as soon as you're done.")
            }
        }
        .tint(.white)
        .preferredColorScheme(.dark)
        .pmPrivacyShield()
        .onAppear { removeStaleExports() }
        .onDisappear { cleanUpExports() }
        // Locking (auto-lock, leaving the app) drops anything decrypted or typed here.
        .onChange(of: store.isUnlocked) { _, unlocked in
            if !unlocked {
                cleanUpExports()
                pendingBackup = nil
                pendingEntries = nil
                importPassphrase = ""
            }
        }
    }

    // MARK: Sections

    private var summarySection: some View {
        let entries = store.entries
        let withTOTP = entries.filter { $0.totp != nil }.count
        let withCodes = entries.filter { !$0.recoveryCodes.isEmpty }.count
        return Section {
            HStack(spacing: 14) {
                PMIconTile(side: 46, symbol: "lock.doc.fill")
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(entries.count) login\(entries.count == 1 ? "" : "s")")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                    Text("\(withTOTP) with 2FA · \(withCodes) with backup codes")
                        .font(.footnote)
                        .foregroundColor(.white.opacity(0.5))
                }
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(PMStyle.card)
    }

    private var encryptedExportSection: some View {
        Section {
            Group {
                if showPassphrase && !capture.isCaptured {
                    TextField("Passphrase (\(Self.minimumPassphrase)+ characters)", text: $passphrase)
                    TextField("Confirm passphrase", text: $confirmPassphrase)
                } else {
                    SecureField("Passphrase (\(Self.minimumPassphrase)+ characters)", text: $passphrase)
                    SecureField("Confirm passphrase", text: $confirmPassphrase)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(.system(.body, design: .monospaced))

            if let s = passphraseStrength {
                PMStrengthMeter(strength: s)
            }
            if !confirmPassphrase.isEmpty && passphrase != confirmPassphrase {
                Label("The passphrases don't match.", systemImage: "xmark.circle")
                    .font(.footnote)
                    .foregroundColor(.orange)
            }

            HStack {
                Button {
                    let suggestion = PasswordGenerator.passphrase(words: 6)
                    passphrase = suggestion
                    confirmPassphrase = suggestion
                    showPassphrase = true
                } label: {
                    Label("Suggest Passphrase", systemImage: "wand.and.stars")
                }
                .buttonStyle(.borderless)
                Spacer()
                Button { showPassphrase.toggle() } label: {
                    Image(systemName: showPassphrase ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .disabled(capture.isCaptured)
                if !passphrase.isEmpty {
                    Button { SecureClipboard.copy(passphrase) } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless)
                }
            }

            Button { createBackup() } label: {
                HStack {
                    Label("Create Encrypted Backup", systemImage: "lock.doc.fill")
                    if isWorking { Spacer(); ProgressView() }
                }
            }
            .disabled(!canCreateBackup)

            if let backupURL {
                ShareLink(item: backupURL) {
                    Label("Save or Share Backup File", systemImage: "square.and.arrow.up")
                }
            }
        } header: {
            Text("Export · Encrypted Backup")
        } footer: {
            Text("Recommended. Includes 2FA keys, backup codes, tags and password history. Encrypted with AES-256-GCM using a key stretched from your passphrase (PBKDF2-SHA512, about a second of work per guess). Write the passphrase down: without it the backup can't be opened.")
        }
        .listRowBackground(PMStyle.card)
    }

    private var csvExportSection: some View {
        Section {
            Toggle("Include 2FA, Tags and Favorites", isOn: $csvExtras)
            Button { confirmCSV = true } label: {
                Label("Export as CSV", systemImage: "tablecells")
            }
            .disabled(!store.isUnlocked || store.entries.isEmpty)

            if let csvURL {
                ShareLink(item: csvURL) {
                    Label("Save or Share CSV File", systemImage: "square.and.arrow.up")
                }
            }
        } header: {
            Text("Export · CSV")
        } footer: {
            Text("For moving to another password manager. The file is not encrypted. Leave the extra columns off for Chrome and Safari.")
        }
        .listRowBackground(PMStyle.card)
    }

    private var importSection: some View {
        Section {
            Button { showImporter = true } label: {
                HStack {
                    Label("Choose File to Import", systemImage: "square.and.arrow.down")
                    if isImporting { Spacer(); ProgressView() }
                }
            }
            .disabled(!store.isUnlocked || isImporting)
        } header: {
            Text("Import")
        } footer: {
            Text("Works with an encrypted backup from this app (old and new format), or a CSV file from Chrome, Safari, Bitwarden, 1Password, LastPass, Firefox, Dashlane or Proton Pass. You see what will change before anything is saved. Logins you already have are skipped. Delete a CSV file after importing it.")
        }
        .listRowBackground(PMStyle.card)
    }

    // MARK: Export

    private func createBackup() {
        let entries = store.entries
        let pass = passphrase
        isWorking = true
        backupURL = nil
        Task {
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try PasswordBackup.encrypt(entries, passphrase: pass)
                }.value
                backupURL = try writeTemp(data, ext: PasswordBackup.fileExtension)
                passphrase = ""
                confirmPassphrase = ""
                showPassphrase = false
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            isWorking = false
        }
    }

    /// Asks for Face ID / passcode again before writing readable passwords to disk.
    private func exportCSV() {
        let extras = csvExtras
        PasswordAutofill.authenticate { success in
            guard success, store.isUnlocked else { return }
            do {
                let text = PasswordCSV.export(store.entries, includeExtras: extras)
                csvURL = try writeTemp(Data(text.utf8), ext: "csv")
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private static let exportPrefix = "Grim-Passwords-"

    private func writeTemp(_ data: Data, ext: String) throws -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let name = "\(Self.exportPrefix)\(formatter.string(from: Date())).\(ext)"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        var mutableURL = url
        try? mutableURL.setResourceValues(values)
        return url
    }

    /// Exported files are removed when the sheet closes.
    private func cleanUpExports() {
        for url in [backupURL, csvURL].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: url)
        }
        backupURL = nil
        csvURL = nil
        passphrase = ""
        confirmPassphrase = ""
        showPassphrase = false
    }

    /// Also removes exports left behind if the app was closed while the sheet was open
    /// (before, a plaintext CSV could stay in the temporary folder).
    private func removeStaleExports() {
        let tmp = FileManager.default.temporaryDirectory
        let files = (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.lastPathComponent.hasPrefix(Self.exportPrefix) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Import

    private func handleImport(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: url) else {
            errorMessage = PasswordTransferError.unreadable.errorDescription
            return
        }
        if PasswordBackup.isBackup(data) {
            pendingBackup = data
            importPassphrase = ""
            passphraseError = nil
            if let info = PasswordBackup.info(data) {
                var text = "Format v\(info.version)"
                if let created = info.created {
                    text += " · made \(created.formatted(date: .abbreviated, time: .shortened))"
                }
                pendingInfo = text
            } else {
                pendingInfo = ""
            }
            showPassphrasePrompt = true
            return
        }
        do {
            prepareImport(try PasswordCSV.parse(data))
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func importBackup() {
        guard let data = pendingBackup else { return }
        let pass = importPassphrase
        importPassphrase = ""
        isImporting = true
        Task {
            do {
                let entries = try await Task.detached(priority: .userInitiated) {
                    try PasswordBackup.decrypt(data, passphrase: pass)
                }.value
                pendingBackup = nil
                passphraseError = nil
                isImporting = false
                prepareImport(entries)
            } catch PasswordTransferError.wrongPassphrase {
                // Keep the file and ask again instead of making you pick it once more.
                isImporting = false
                passphraseError = PasswordTransferError.wrongPassphrase.errorDescription
                if pendingBackup != nil { showPassphrasePrompt = true }
            } catch {
                isImporting = false
                pendingBackup = nil
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    /// Shows what the import will do before saving anything.
    private func prepareImport(_ entries: [PasswordEntry]) {
        guard let preview = store.previewImport(entries) else {
            errorMessage = PasswordTransferError.locked.errorDescription
            return
        }
        if preview.added + preview.updated == 0 {
            resultMessage = "Nothing new: you already have all \(entries.count) login\(entries.count == 1 ? "" : "s") in this file."
            return
        }
        pendingEntries = entries
        pendingSummary = preview.summary
        showImportConfirm = true
    }

    private func applyPendingImport() {
        guard let entries = pendingEntries else { return }
        pendingEntries = nil
        guard let result = store.importEntries(entries) else {
            errorMessage = PasswordTransferError.locked.errorDescription
            return
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        var message = "Added \(result.added) login\(result.added == 1 ? "" : "s")."
        if result.updated > 0 {
            message += " Updated \(result.updated) from newer copies in the file."
        }
        if result.skipped > 0 {
            message += " Skipped \(result.skipped) you already had."
        }
        resultMessage = message
    }
}
