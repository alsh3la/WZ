//
//  Drop protocol v2: the iPhone code (FileManager/DropTransfer.swift) against protocol-vectors.json.
//  The Windows app runs the same file in alsh3la/GrimDrop (tests/protocol).
//  Not part of the Xcode project. On a Mac: Tests/Protocol/run.sh
//

import Foundation
import CryptoKit

/// DropTransfer.swift zips folders with the app's LibraryZip; the tests never send a folder.
enum LibraryZip {
    static func zip(items: [URL], to: URL) throws { throw CocoaError(.featureUnsupported) }
}

struct Vectors: Decodable {
    struct Limits: Decodable { let chunk, maxHeader, maxRecord: Int }
    struct Sides: Decodable { let i, r: String }
    struct Handshake: Decodable {
        let name, i2r, r2i, code: String
        let `private`, `public`: [String: String]
        let fingerprint: Sides
    }
    struct Step: Decodable { let name, plaintext, record: String; let `repeat`: Int }
    struct Records: Decodable { let key: String; let steps: [Step] }
    struct Wake: Decodable { let mac, packet: String }

    let version: Int
    let serviceType: String
    let limits: Limits
    let kinds: [String: UInt8]
    let handshakes: [Handshake]
    let records: Records
    let nameOrder: [String]
    let wake: Wake
}

var passed = 0, failed = 0

func check(_ what: String, _ ok: Bool, _ detail: String? = nil) {
    if ok { passed += 1; return }
    failed += 1
    print("FAILED  \(what)" + (detail.map { "\n        \($0)" } ?? ""))
}

func same(_ what: String, _ expected: String, _ actual: String) {
    check(what, expected == actual, "expected \(expected)\n        got      \(actual)")
}

func bytes(_ hex: String) -> Data {
    let digits = Array(hex)
    return Data(stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...$0 + 1]), radix: 16)! })
}

func hex(_ key: SymmetricKey) -> String { key.withUnsafeBytes { DropCrypto.hex($0) } }

/// Everything in `part` is in `all`, with the same names and values.
func contains(_ all: Any?, _ part: Any) -> Bool {
    switch part {
    case let part as [String: Any]:
        guard let all = all as? [String: Any] else { return false }
        return part.allSatisfy { contains(all[$0.key], $0.value) }
    case let part as [Any]:
        guard let all = all as? [Any], all.count == part.count else { return false }
        return zip(all, part).allSatisfy { contains($0, $1) }
    default:
        return (all as? NSObject) == (part as? NSObject)
    }
}

let file = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let vectors = try JSONDecoder().decode(Vectors.self, from: file)
let raw = try JSONSerialization.jsonObject(with: file) as! [String: Any]

// Constants

check("version", vectors.version == DropWire.version)
same("service type", vectors.serviceType, DropWire.serviceType)
check("chunk size", vectors.limits.chunk == DropWire.chunk)
check("largest hello", vectors.limits.maxHeader == DropWire.maxHeader)
check("largest record", vectors.limits.maxRecord == DropWire.maxRecord)
for (name, number) in vectors.kinds {
    same("kind \(number)", name, DropWire.Kind(rawValue: number).map { "\($0)" } ?? "none")
}
check("kinds: no extra ones", (0...UInt8.max).filter { DropWire.Kind(rawValue: $0) != nil }.count == vectors.kinds.count)

// Handshake: both sides derive the same keys and pairing code

for h in vectors.handshakes {
    let name = "handshake \(h.name)"
    func key(_ side: String) throws -> P256.KeyAgreement.PrivateKey { try .init(rawRepresentation: bytes(h.private[side]!)) }
    let ie = try key("i.e"), iS = try key("i.s"), re = try key("r.e"), rs = try key("r.s")

    for (side, k) in ["i.e": ie, "i.s": iS, "r.e": re, "r.s": rs] {
        same("\(name): public key \(side)", h.public[side]!, DropCrypto.hex(k.publicKey.x963Representation))
    }
    same("\(name): fingerprint of the dialing side", h.fingerprint.i, DropCrypto.fingerprint(iS.publicKey.x963Representation))
    same("\(name): fingerprint of the answering side", h.fingerprint.r, DropCrypto.fingerprint(rs.publicKey.x963Representation))

    let i = try DropCrypto.derive(outgoing: true, myE: ie, myS: iS, peerE: re.publicKey, peerS: rs.publicKey)
    same("\(name): dialing side, send key", h.i2r, hex(i.send))
    same("\(name): dialing side, receive key", h.r2i, hex(i.receive))
    same("\(name): dialing side, code", h.code, i.code)

    let r = try DropCrypto.derive(outgoing: false, myE: re, myS: rs, peerE: ie.publicKey, peerS: iS.publicKey)
    same("\(name): answering side, send key", h.r2i, hex(r.send))
    same("\(name): answering side, receive key", h.i2r, hex(r.receive))
    same("\(name): answering side, code", h.code, r.code)
}

// Records: exact bytes, in counter order, both directions

let recordKey = SymmetricKey(data: bytes(vectors.records.key))
func cipher() -> DropCipher { DropCipher(send: recordKey, receive: recordKey) }
func body(_ record: Data) -> Data { Data(record.dropFirst(4)) }

let sender = cipher(), receiver = cipher()
for step in vectors.records.steps {
    let plaintext = bytes(step.plaintext)
    var record = Data()
    for n in 0..<step.repeat {
        record = try sender.seal(plaintext)
        if n < step.repeat - 1 { _ = try receiver.open(body(record)) }
    }
    same("record: \(step.name), sealed", step.record, DropCrypto.hex(record))
    let opened = try? receiver.open(body(bytes(step.record)))
    same("record: \(step.name), opened", step.plaintext, opened.map { DropCrypto.hex($0) } ?? "refused")
}

// Damaged, repeated and too short records are refused

let first = body(bytes(vectors.records.steps[0].record))
for at in [0, first.count - 1] {
    var damaged = first
    damaged[at] ^= 1
    check("a record with byte \(at) changed is refused", (try? cipher().open(damaged)) == nil)
}
let once = cipher()
_ = try once.open(first)
check("the same record sent twice is refused", (try? once.open(first)) == nil)
check("a record that's too short is refused", (try? cipher().open(Data(count: 16))) == nil)

// Messages: every field survives decode → encode under the same name

for message in raw["messages"] as! [[String: Any]] {
    let name = message["kind"] as! String
    let header = message["header"] as! [String: Any]
    do {
        let decoded = try JSONDecoder().decode(DropWire.Header.self, from: JSONSerialization.data(withJSONObject: header))
        let sent = DropWire.message(DropWire.Kind(rawValue: vectors.kinds[name]!)!, decoded)
        check("message \(name): kind byte", sent.first == vectors.kinds[name])
        let again = try JSONSerialization.jsonObject(with: Data(sent.dropFirst()))
        check("message \(name): fields", contains(again, header), "expected \(header)\n        got      \(again)")
    } catch {
        check("message \(name)", false, "\(error)")
    }
}

let hello = DropWire.frame(.hello, .init(name: "RS", v: 2))
check("hello frame: [1][length, big-endian][JSON]",
      hello[0] == 1 && Int(DropWire.uint32(hello[1..<5])) == hello.count - 5
          && (try? JSONDecoder().decode(DropWire.Header.self, from: Data(hello.dropFirst(5))))?.name == "RS")

// Which side dials

for (a, left) in vectors.nameOrder.enumerated() {
    for (b, right) in vectors.nameOrder.enumerated() {
        check("“\(left)” before “\(right)”", DropWire.precedes(left, right) == (a < b))
    }
}

// Wake-on-LAN

same("wake packet", vectors.wake.packet, WakeOnLAN.packet(vectors.wake.mac).map { DropCrypto.hex($0) } ?? "none")
check("a bad MAC address gives no packet", WakeOnLAN.packet("AA:BB") == nil)

print("Protocol: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
