import CryptoKit
import Foundation

/// Pairing a phone with the TV. Both make a key pair; the TV first commits to its half, so nobody in between can pick
/// one that gives the same code. Both then show a code made from everything exchanged: the same on both screens means
/// nobody is in between, and Allow on the TV means the phone's owner is in the room.
enum LinkPairing {
    struct Half {
        let key = Curve25519.KeyAgreement.PrivateKey()
        let nonce = LinkPairing.random(16)
        var publicKey: Data { key.publicKey.rawRepresentation }
        var commitment: Data { LinkPairing.commitment(publicKey: publicKey, nonce: nonce) }
    }

    /// What both sides saw, in one order.
    struct Exchange {
        let tvID: String, phoneID: String
        let tvKey: Data, tvNonce: Data, phoneKey: Data, phoneNonce: Data

        var digest: Data {
            var hash = SHA256()
            for part in [Data("putio-chill-link-1".utf8), Data(tvID.utf8), Data(phoneID.utf8), tvKey, tvNonce, phoneKey, phoneNonce] {
                withUnsafeBytes(of: UInt32(part.count).bigEndian) { hash.update(bufferPointer: $0) }
                hash.update(data: part)
            }
            return Data(hash.finalize())
        }
    }

    static func random(_ count: Int) -> Data { SymmetricKey(size: .init(bitCount: count * 8)).withUnsafeBytes { Data($0) } }

    static func commitment(publicKey: Data, nonce: Data) -> Data { Data(SHA256.hash(data: publicKey + nonce)) }

    static func finish(_ mine: Half, theirs: Data, exchange: Exchange) throws -> (code: String, key: Data) {
        let shared = try mine.key.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: theirs))
        let digest = exchange.digest
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: digest, sharedInfo: Data("link key".utf8), outputByteCount: 32)
        let number = digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 10_000
        return (String(format: "%04d", Int(number)), key.withUnsafeBytes { Data($0) })
    }

    static func proof(key: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data("allowed".utf8), using: SymmetricKey(data: key)))
    }

    static func isProof(_ proof: Data, key: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: Data("allowed".utf8), using: SymmetricKey(data: key))
    }
}

/// One connection's encryption: a key for each direction, new for every connection, and a count so a message can't be
/// repeated, dropped or moved.
struct LinkChannel {
    enum Role { case tv, phone }
    struct Broken: Error {}

    private let sendKey: SymmetricKey, receiveKey: SymmetricKey
    private var sent: UInt64 = 0, received: UInt64 = 0

    init(key: Data, phoneNonce: Data, tvNonce: Data, role: Role) {
        func derived(_ info: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key), salt: phoneNonce + tvNonce, info: Data(info.utf8), outputByteCount: 32)
        }
        let fromTV = derived("tv to phone"), fromPhone = derived("phone to tv")
        sendKey = role == .tv ? fromTV : fromPhone
        receiveKey = role == .tv ? fromPhone : fromTV
    }

    private static func nonce(_ count: UInt64) throws -> ChaChaPoly.Nonce {
        try ChaChaPoly.Nonce(data: Data(count: 4) + withUnsafeBytes(of: count.bigEndian) { Data($0) })
    }

    mutating func seal(_ data: Data) throws -> Data {
        defer { sent += 1 }
        let box = try ChaChaPoly.seal(data, using: sendKey, nonce: Self.nonce(sent))
        // A copy: the box's parts are slices that don't start at index 0.
        return Data(box.ciphertext + box.tag)
    }

    mutating func open(_ data: Data) throws -> Data {
        guard data.count >= 16 else { throw Broken() }
        let box = try ChaChaPoly.SealedBox(nonce: Self.nonce(received), ciphertext: data.dropLast(16), tag: data.suffix(16))
        let opened = try ChaChaPoly.open(box, using: receiveKey)
        received += 1
        return opened
    }
}
