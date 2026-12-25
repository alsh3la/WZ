//
//  CarFaces.swift
//  Pictures of contacts for the car: Bluetooth+ fills its screen with one when that person calls.
//  They go to the paired car only (CarLink.swift). Needs NSContactsUsageDescription in Info.plist.
//

import Contacts
import CryptoKit
import UIKit

nonisolated enum CarFaces {
    /// A contact with a picture and a phone number. The car learns the id and the numbers, never the name.
    struct Face: Sendable {
        let contact: String     // how iOS finds it again
        let id: String
        let version: String     // changes with the picture or the numbers
        let numbers: [String]
    }

    static let most = 1000

    static func requestAccess() async -> Bool {
        (try? await CNContactStore().requestAccess(for: .contacts)) ?? false
    }

    static var isAllowed: Bool {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        return status == .authorized || status == .limited
    }

    /// Reads only the small pictures, to see which ones changed.
    static func all() async throws -> [Face] {
        try await Task.detached(priority: .utility) {
            let keys = [CNContactPhoneNumbersKey, CNContactThumbnailImageDataKey].map { $0 as CNKeyDescriptor }
            var faces: [Face] = []
            try CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { contact, stop in
                guard let small = contact.thumbnailImageData, !contact.phoneNumbers.isEmpty else { return }
                let numbers = contact.phoneNumbers.map { $0.value.stringValue }
                faces.append(Face(contact: contact.identifier,
                                  id: short(Data(contact.identifier.utf8)),
                                  version: short(small + Data(numbers.joined(separator: "\n").utf8)),
                                  numbers: numbers))
                if faces.count >= most { stop.pointee = true }
            }
            return faces
        }.value
    }

    /// What the car keeps, with the picture cut to the height of its screen. Nil when the picture can't be read.
    static func body(_ face: Face) async -> Data? {
        await Task.detached(priority: .utility) {
            let keys = [CNContactImageDataKey, CNContactThumbnailImageDataKey].map { $0 as CNKeyDescriptor }
            guard let contact = try? CNContactStore().unifiedContact(withIdentifier: face.contact, keysToFetch: keys),
                  let image = (contact.imageData ?? contact.thumbnailImageData).flatMap({ UIImage(data: $0) }),
                  image.size.width > 0, image.size.height > 0 else { return nil }
            let side: CGFloat = 600
            let scale = max(side / image.size.width, side / image.size.height)
            let drawn = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let picture = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
                .jpegData(withCompressionQuality: 0.8) { _ in
                    image.draw(in: CGRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2,
                                          width: drawn.width, height: drawn.height))
                }
            let told: [String: Any] = ["id": face.id, "v": face.version, "numbers": face.numbers,
                                       "picture": picture.base64EncodedString()]
            return try? JSONSerialization.data(withJSONObject: told)
        }.value
    }

    private static func short(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
