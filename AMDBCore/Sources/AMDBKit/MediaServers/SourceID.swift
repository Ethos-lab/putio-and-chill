import CryptoKit
import Foundation

/// Stable `Int64` ids for items that don't come from put.io. put.io ids are always positive; these are always
/// negative (never 0), so the two can't collide, and they are the same on every device.
public enum SourceID {
    public static func stable(_ key: String) -> Int64 {
        let digest = SHA256.hash(data: Data(key.utf8))
        var value: UInt64 = 0
        for byte in digest.prefix(8) { value = (value << 8) | UInt64(byte) }
        let id = Int64(bitPattern: value | (1 << 63))
        return id == Int64.min ? Int64.min + 1 : id
    }
}
