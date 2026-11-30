import CommonCrypto
import Foundation

/// The parent PIN that guards leaving a Kids profile, Settings and Manage Profiles. Only a salted PBKDF2 hash is kept,
/// in the main profile's file (`Profile.kidsPin`); the digits are never stored or logged. Four digits are a parental
/// lock, not security against an adult.
public struct KidsPin: Codable, Sendable, Equatable {
    public static let rounds = 100_000
    public static let saltLength = 16
    public static let hashLength = 32
    public static let digits = 4

    public var salt: Data
    public var hash: Data
    /// When it was set; the newest wins when two copies merge.
    public var at: Date

    enum CodingKeys: String, CodingKey { case salt, hash, at }

    /// "No PIN" written down, with its date: deleting a Kids profile clears the PIN on every device (the newest
    /// record wins a merge, as a set PIN does). Same shape on disk as a PIN, empty, so an older build reads it.
    public static func cleared(at date: Date) -> KidsPin { KidsPin(salt: Data(), hash: Data(), at: date) }

    public var isCleared: Bool { salt.isEmpty && hash.isEmpty }

    public static func isValid(_ pin: String) -> Bool {
        pin.count == digits && pin.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// A new PIN with a fresh random salt (tests pass their own). Nil for anything but 4 digits.
    public static func make(_ pin: String, now: Date, salt: Data? = nil) -> KidsPin? {
        guard isValid(pin) else { return nil }
        let salt = salt ?? Data((0..<saltLength).map { _ in UInt8.random(in: .min ... .max) })
        guard let hash = derive(pin, salt: salt, rounds: rounds, length: hashLength) else { return nil }
        return KidsPin(salt: salt, hash: hash, at: now)
    }

    public func matches(_ pin: String) -> Bool {
        // A stored copy of any other size isn't one this build made: never a match.
        guard Self.isValid(pin), salt.count == Self.saltLength, hash.count == Self.hashLength,
              let candidate = Self.derive(pin, salt: salt, rounds: Self.rounds, length: Self.hashLength) else { return false }
        // Every byte compared, so the time taken doesn't tell how much matched.
        return zip(candidate, hash).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// The one set last (none never wins over one).
    public static func newest(_ a: KidsPin?, _ b: KidsPin?) -> KidsPin? {
        guard let a else { return b }
        guard let b else { return a }
        return b.at > a.at ? b : a
    }

    /// PBKDF2-HMAC-SHA256.
    static func derive(_ password: String, salt: Data, rounds: Int, length: Int) -> Data? {
        let password = Array(password.utf8).map { CChar(bitPattern: $0) }
        var derived = Data(count: length)
        let status = derived.withUnsafeMutableBytes { out in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, password.count,
                                     saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds),
                                     out.bindMemory(to: UInt8.self).baseAddress, length)
            }
        }
        return status == kCCSuccess ? derived : nil
    }
}

/// Wrong PINs on this device: five in a row and the PIN pad refuses for a minute. Kept in UserDefaults, so a relaunch
/// doesn't reset it.
public struct PinAttempts: Codable, Sendable, Equatable {
    public static let maxWrong = 5
    public static let lockout: TimeInterval = 60
    static let key = "amdb.kids.pinAttempts"

    public var wrongInARow = 0
    public var lockedUntil: Date?

    public init() {}

    /// Seconds left of the lock; nil when the pad takes a PIN.
    public func lockedFor(now: Date) -> TimeInterval? {
        guard let lockedUntil else { return nil }
        let left = lockedUntil.timeIntervalSince(now)
        // Further ahead than the lockout: the clock moved back, so it isn't a lock (never longer than a minute).
        return left > 0 && left <= Self.lockout ? left : nil
    }

    public mutating func record(correct: Bool, now: Date) {
        if correct { self = PinAttempts(); return }
        // A try during the lock doesn't count.
        guard lockedFor(now: now) == nil else { return }
        if lockedUntil != nil { lockedUntil = nil }
        wrongInARow += 1
        if wrongInARow >= Self.maxWrong {
            lockedUntil = now.addingTimeInterval(Self.lockout)
            wrongInARow = 0
        }
    }

    public static func load(from defaults: UserDefaults) -> PinAttempts {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(PinAttempts.self, from: $0) } ?? PinAttempts()
    }

    public func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}
