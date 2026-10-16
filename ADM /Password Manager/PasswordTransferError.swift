//
//  PasswordTransferError.swift
//  Grim
//
//  Created by rs on 15/10/2026.
//


//
//  PasswordTransfer.swift
//  Grim
//
//  Export & import for the Password Manager (PasswordManager.swift).
//
//  • PasswordBackup        – encrypted backup file (.grimpw): AES-256-GCM, key from a
//                            passphrase via PBKDF2-HMAC-SHA256 (200,000 rounds, random salt)
//  • PasswordCSV           – plain CSV export / import (Chrome, Bitwarden, 1Password,
//                            Apple Passwords and similar column layouts)
//  • PasswordTransferView  – the sheet opened from the Password Manager's header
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

    var errorDescription: String? {
        switch self {
        case .unreadable:        return "That file couldn't be read."
        case .wrongPassphrase:   return "Wrong passphrase, or the backup file is damaged."
        case .encryptionFailed:  return "The backup couldn't be created."
        case .noPasswordColumn:  return "No password column was found. The first row of a CSV file must list its column names."
        case .nothingToImport:   return "No logins were found in that file."
        }
    }
}

// MARK: - Encrypted backup

enum PasswordBackup {
    static let fileExtension = "grimpw"
    private static let formatName = "grim-passwords"
    private static let rounds = 200_000

    private struct Envelope: Codable {
        var format = PasswordBackup.formatName
        var version = 1
        var kdf = "pbkdf2-sha256"
        var iterations: Int
        var salt: String    // base64
        var data: String    // base64 of AES-GCM nonce + ciphertext + tag
    }

    /// True when `data` looks like a backup made by `encrypt`.
    static func isBackup(_ data: Data) -> Bool {
        guard let env = try? JSONDecoder().decode(Envelope.self, from: data) else { return false }
        return env.format == formatName
    }

    static func encrypt(_ entries: [PasswordEntry], passphrase: String) throws -> Data {
        let payload = try JSONEncoder().encode(entries)

        var saltBytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, saltBytes.count, &saltBytes) == errSecSuccess else {
            throw PasswordTransferError.encryptionFailed
        }
        let salt = Data(saltBytes)

        guard let key = deriveKey(passphrase: passphrase, salt: salt, iterations: rounds),
              let sealed = try? AES.GCM.seal(payload, using: key),
              let combined = sealed.combined else {
            throw PasswordTransferError.encryptionFailed
        }

        let envelope = Envelope(iterations: rounds,
                                salt: salt.base64EncodedString(),
                                data: combined.base64EncodedString())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(envelope)
    }

    static func decrypt(_ file: Data, passphrase: String) throws -> [PasswordEntry] {
        guard let env = try? JSONDecoder().decode(Envelope.self, from: file),
              env.format == formatName,
              let salt = Data(base64Encoded: env.salt),
              let combined = Data(base64Encoded: env.data),
              env.iterations > 0 else {
            throw PasswordTransferError.unreadable
        }
        guard let key = deriveKey(passphrase: passphrase, salt: salt, iterations: env.iterations),
              let box = try? AES.GCM.SealedBox(combined: combined),
              let plain = try? AES.GCM.open(box, using: key) else {
            throw PasswordTransferError.wrongPassphrase
        }
        guard let entries = try? JSONDecoder().decode([PasswordEntry].self, from: plain) else {
            throw PasswordTransferError.unreadable
        }
        return entries
    }

    private static func deriveKey(passphrase: String, salt: Data, iterations: Int) -> SymmetricKey? {
        let password = Array(passphrase.utf8CString)     // includes the trailing NUL
        var derived = [UInt8](repeating: 0, count: 32)
        let status: Int32 = salt.withUnsafeBytes { saltRaw in
            derived.withUnsafeMutableBytes { outRaw in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    password, password.count - 1,
                    saltRaw.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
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

    // MARK: Export

    static func export(_ entries: [PasswordEntry]) -> String {
        let sorted = entries.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
        var lines = [header.joined(separator: ",")]
        for e in sorted {
            let fields = [e.title, e.website, e.username, e.password, e.notes]
            lines.append(fields.map(escape).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    private static func escape(_ s: String) -> String {
        guard s.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    // MARK: Import

    static func parse(_ data: Data) throws -> [PasswordEntry] {
        guard var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw PasswordTransferError.unreadable
        }
        text = text.replacingOccurrences(of: "\u{FEFF}", with: "")

        let rows = parseRows(text)
        guard let headerRow = rows.first else { throw PasswordTransferError.nothingToImport }
        let names = headerRow.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }

        func column(_ options: [String]) -> Int? {
            names.firstIndex { options.contains($0) }
        }
        guard let passwordCol = column(["password", "login_password", "pass"]) else {
            throw PasswordTransferError.noPasswordColumn
        }
        let titleCol = column(["name", "title", "account"])
        let urlCol = column(["url", "website", "login_uri", "web site", "origin"])
        let userCol = column(["username", "login_username", "user name", "user", "login", "email"])
        let noteCol = column(["note", "notes", "extra", "comments"])

        func value(_ row: [String], _ col: Int?) -> String {
            guard let col, col < row.count else { return "" }
            return row[col].trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var entries: [PasswordEntry] = []
        for row in rows.dropFirst() {
            // Passwords are kept exactly as written (no trimming).
            guard passwordCol < row.count, !row[passwordCol].isEmpty else { continue }
            var entry = PasswordEntry()
            entry.password = row[passwordCol]
            entry.website = value(row, urlCol)
            entry.username = value(row, userCol)
            entry.notes = row.indices.contains(noteCol ?? -1) ? row[noteCol!] : ""
            var title = value(row, titleCol)
            if title.isEmpty { title = PasswordAutofill.normalizedHost(entry.website) ?? "Untitled" }
            entry.title = title
            entries.append(entry)
        }
        guard !entries.isEmpty else { throw PasswordTransferError.nothingToImport }
        return entries
    }

    /// RFC 4180 style: quoted fields, doubled quotes, commas and line breaks inside quotes.
    private static func parseRows(_ text: String) -> [[String]] {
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
            } else if c == "," {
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
    @Environment(\.dismiss) private var dismiss

    // Export
    @State private var passphrase = ""
    @State private var confirmPassphrase = ""
    @State private var isWorking = false
    @State private var backupURL: URL?
    @State private var csvURL: URL?
    @State private var confirmCSV = false

    // Import
    @State private var showImporter = false
    @State private var pendingBackup: Data?
    @State private var importPassphrase = ""
    @State private var showPassphrasePrompt = false

    // Feedback
    @State private var resultMessage: String?
    @State private var errorMessage: String?

    private var canCreateBackup: Bool {
        store.isUnlocked && !store.entries.isEmpty && !isWorking
            && passphrase.count >= 8 && passphrase == confirmPassphrase
    }

    var body: some View {
        NavigationStack {
            Form {
                if !store.isUnlocked {
                    Section {
                        Label("Unlock the Password Manager first.", systemImage: "lock.fill")
                            .foregroundColor(.white.opacity(0.7))
                    }
                    .listRowBackground(Color.white.opacity(0.06))
                }

                encryptedExportSection
                csvExportSection
                importSection
            }
            .scrollContentBackground(.hidden)
            .background { AppHeaderTheme.backgroundView() }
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
                Button("Import") { importBackup() }
                Button("Cancel", role: .cancel) { pendingBackup = nil }
            } message: {
                Text("Enter the passphrase you chose when you created this backup.")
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
        .onDisappear { cleanUpExports() }
    }

    // MARK: Sections

    private var encryptedExportSection: some View {
        Section {
            SecureField("Passphrase (8+ characters)", text: $passphrase)
                .textInputAutocapitalization(.never)
            SecureField("Confirm passphrase", text: $confirmPassphrase)
                .textInputAutocapitalization(.never)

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
            Text("Recommended. The file is encrypted with your passphrase and can only be opened by this app. If you forget the passphrase the backup can't be recovered.")
        }
        .listRowBackground(Color.white.opacity(0.06))
    }

    private var csvExportSection: some View {
        Section {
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
            Text("For moving to another password manager. The file is not encrypted.")
        }
        .listRowBackground(Color.white.opacity(0.06))
    }

    private var importSection: some View {
        Section {
            Button { showImporter = true } label: {
                Label("Choose File to Import", systemImage: "square.and.arrow.down")
            }
            .disabled(!store.isUnlocked)
        } header: {
            Text("Import")
        } footer: {
            Text("Works with an encrypted backup from this app, or a CSV file from Chrome, Bitwarden, 1Password or Apple Passwords. Logins you already have are skipped. Delete a CSV file after importing it.")
        }
        .listRowBackground(Color.white.opacity(0.06))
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
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            isWorking = false
        }
    }

    /// Asks for Face ID / passcode again before writing readable passwords to disk.
    private func exportCSV() {
        PasswordAutofill.authenticate { success in
            guard success else { return }
            do {
                let text = PasswordCSV.export(store.entries)
                csvURL = try writeTemp(Data(text.utf8), ext: "csv")
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func writeTemp(_ data: Data, ext: String) throws -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let name = "Grim-Passwords-\(formatter.string(from: Date())).\(ext)"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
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
            showPassphrasePrompt = true
            return
        }
        do {
            finishImport(try PasswordCSV.parse(data))
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func importBackup() {
        guard let data = pendingBackup else { return }
        let pass = importPassphrase
        pendingBackup = nil
        importPassphrase = ""
        Task {
            do {
                let entries = try await Task.detached(priority: .userInitiated) {
                    try PasswordBackup.decrypt(data, passphrase: pass)
                }.value
                finishImport(entries)
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func finishImport(_ entries: [PasswordEntry]) {
        let result = store.merge(entries)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        var message = "Added \(result.added) login\(result.added == 1 ? "" : "s")."
        if result.skipped > 0 {
            message += " Skipped \(result.skipped) you already had."
        }
        resultMessage = message
    }
}
