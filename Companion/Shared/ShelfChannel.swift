//
//  ShelfChannel.swift
//  Pairing, key agreement and framing shared by the Mac app and the iOS reader.
//  See Companion/PROTOCOL.md.
//

import CryptoKit
import Foundation

enum ShelfError: Error, Equatable {
    case badPairingCode
    case badHandshake
    case badFrame
    case closed
    case timedOut
    case remote(String)
}

struct ShelfPairing: Codable, Equatable, Identifiable {
    var v = 1
    var sid: String
    var name: String
    var hosts: [String]
    var port: UInt16
    var did: String
    var key: String

    var id: String { sid }
    var deviceID: Data? { Data(shelfHex: did).flatMap { $0.count == 16 ? $0 : nil } }
    var secret: Data? { Data(shelfBase64URL: key).flatMap { $0.count == 32 ? $0 : nil } }

    var url: URL? {
        guard let json = try? JSONEncoder().encode(self) else { return nil }
        return URL(string: "mdshelf://pair?d=" + json.shelfBase64URL)
    }

    static func parse(_ text: String) throws -> ShelfPairing {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "mdshelf://pair?d="
        guard trimmed.utf8.count <= 4096, trimmed.hasPrefix(prefix),
              let json = Data(shelfBase64URL: String(trimmed.dropFirst(prefix.count))),
              let pairing = try? JSONDecoder().decode(ShelfPairing.self, from: json),
              pairing.v == 1, pairing.port != 0, pairing.secret != nil,
              pairing.did.range(of: #"\A[A-Fa-f0-9]{32}\z"#, options: .regularExpression) != nil,
              // A server ID is both a Bonjour instance and a folder beside the GitHub cache.
              pairing.sid.range(of: #"\A[A-Za-z0-9-]{1,63}\z"#, options: .regularExpression) != nil,
              pairing.sid.lowercased() != "github",
              !pairing.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              pairing.name.utf8.count <= 255,
              !pairing.name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
              pairing.hosts.count <= 8, pairing.hosts.allSatisfy(validHost)
        else { throw ShelfError.badPairingCode }
        return pairing
    }

    /// v1 sends numeric IPv4 addresses. An empty list falls back to Bonjour.
    private static func validHost(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            guard let number = UInt8(part) else { return false }
            return String(number) == part
        }
    }
}

enum ShelfWire {
    static let serviceType = "_mdshelf._tcp"
    static let defaultPort: UInt16 = 47391
    static let magic = Data("MDS1".utf8)
    static let clientHelloLength = 4 + 16 + 65
    static let serverHelloLength = 4 + 65
    static let maxRequest = 64 * 1024
    static let maxResponse = 32 * 1024 * 1024

    static func frameLength(_ prefix: Data) -> Int {
        prefix.reduce(0) { ($0 << 8) | Int($1) }
    }

    static func bigEndian32(_ value: Int) -> Data {
        withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
    }
}

struct ShelfMessage {
    var header: [String: Any]
    var body = Data()

    func encoded() throws -> Data {
        let json = try JSONSerialization.data(withJSONObject: header, options: [.sortedKeys])
        return ShelfWire.bigEndian32(json.count) + json + body
    }

    static func decode(_ data: Data) throws -> ShelfMessage {
        let bytes = Data(data)
        guard bytes.count >= 4 else { throw ShelfError.badFrame }
        let length = ShelfWire.frameLength(bytes.prefix(4))
        guard length <= bytes.count - 4,
              let header = try? JSONSerialization.jsonObject(with: bytes[4 ..< 4 + length]) as? [String: Any]
        else { throw ShelfError.badFrame }
        return ShelfMessage(header: header, body: Data(bytes[(4 + length)...]))
    }
}

/// One side of an established session. Not thread safe: use it from one queue or actor.
final class ShelfSession {
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    private init(send: SymmetricKey, receive: SymmetricKey) {
        sendKey = send
        receiveKey = receive
    }

    static func clientHello(deviceID: Data, key: P256.KeyAgreement.PrivateKey) -> Data {
        ShelfWire.magic + deviceID + key.publicKey.x963Representation
    }

    static func client(hello: Data, reply: Data, key: P256.KeyAgreement.PrivateKey, secret: Data) throws -> ShelfSession {
        let reply = Data(reply)
        guard reply.count == ShelfWire.serverHelloLength, reply.prefix(4) == ShelfWire.magic else {
            throw ShelfError.badHandshake
        }
        let keys = try derive(key: key, peer: reply.suffix(65), secret: secret, transcript: hello + reply)
        return ShelfSession(send: keys.c2s, receive: keys.s2c)
    }

    static func deviceID(inHello hello: Data) throws -> Data {
        let hello = Data(hello)
        guard hello.count == ShelfWire.clientHelloLength, hello.prefix(4) == ShelfWire.magic else {
            throw ShelfError.badHandshake
        }
        return Data(hello[4 ..< 20])
    }

    static func server(hello: Data, secret: Data,
                       key: P256.KeyAgreement.PrivateKey = .init()) throws -> (session: ShelfSession, reply: Data) {
        let reply = ShelfWire.magic + key.publicKey.x963Representation
        let keys = try derive(key: key, peer: Data(hello).suffix(65), secret: secret, transcript: hello + reply)
        return (ShelfSession(send: keys.s2c, receive: keys.c2s), reply)
    }

    private static func derive(key: P256.KeyAgreement.PrivateKey, peer: Data, secret: Data,
                               transcript: Data) throws -> (c2s: SymmetricKey, s2c: SymmetricKey) {
        guard let peerKey = try? P256.KeyAgreement.PublicKey(x963Representation: Data(peer)),
              let shared = try? key.sharedSecretFromKeyAgreement(with: peerKey)
        else { throw ShelfError.badHandshake }
        let ikm = SymmetricKey(data: shared.withUnsafeBytes { Data($0) } + secret)
        let salt = Data(SHA256.hash(data: transcript))
        func expand(_ info: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: Data(info.utf8), outputByteCount: 32)
        }
        return (expand("mdshelf c2s"), expand("mdshelf s2c"))
    }

    private static func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce {
        try AES.GCM.Nonce(data: Data(count: 4) + withUnsafeBytes(of: counter.bigEndian) { Data($0) })
    }

    /// Returns the complete frame, including its length prefix.
    func seal(_ message: ShelfMessage) throws -> Data {
        let box = try AES.GCM.seal(try message.encoded(), using: sendKey, nonce: Self.nonce(sent))
        sent += 1
        let payload = box.ciphertext + box.tag
        return ShelfWire.bigEndian32(payload.count) + payload
    }

    /// Takes a frame without its length prefix.
    func open(_ payload: Data) throws -> ShelfMessage {
        let payload = Data(payload)
        guard payload.count >= 16 else { throw ShelfError.badFrame }
        guard let box = try? AES.GCM.SealedBox(nonce: Self.nonce(received), ciphertext: payload.dropLast(16),
                                               tag: payload.suffix(16)),
              let plain = try? AES.GCM.open(box, using: receiveKey)
        else { throw ShelfError.badFrame }
        received += 1
        return try ShelfMessage.decode(plain)
    }
}

extension Data {
    var shelfHex: String { map { String(format: "%02x", $0) }.joined() }

    init?(shelfHex text: String) {
        let digits = Array(text.utf8)
        guard digits.count % 2 == 0 else { return nil }
        var bytes = Data()
        for i in stride(from: 0, to: digits.count, by: 2) {
            guard let pair = String(bytes: digits[i ..< i + 2], encoding: .ascii), let byte = UInt8(pair, radix: 16)
            else { return nil }
            bytes.append(byte)
        }
        self = bytes
    }

    var shelfBase64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(shelfBase64URL text: String) {
        var base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base += String(repeating: "=", count: (4 - base.count % 4) % 4)
        self.init(base64Encoded: base)
    }
}
