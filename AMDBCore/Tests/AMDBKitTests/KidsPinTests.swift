import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

@Suite struct KidsPinTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15T08:00:00Z

    @Test func pbkdf2MatchesTheRFC7914Vector() throws {
        // RFC 7914 §11: PBKDF2-HMAC-SHA256, P = "passwd", S = "salt", c = 1 (first 32 bytes of dkLen 64).
        let key = try #require(KidsPin.derive("passwd", salt: Data("salt".utf8), rounds: 1, length: 32))
        #expect(key.map { String(format: "%02x", $0) }.joined()
                == "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc")
    }

    @Test func makesAndChecksAFourDigitPin() throws {
        let pin = try #require(KidsPin.make("1234", now: Self.t0))
        #expect(pin.salt.count == 16)
        #expect(pin.hash.count == 32)
        #expect(pin.matches("1234"))
        #expect(!pin.matches("1235"))
        #expect(!pin.matches("12345"))
        #expect(KidsPin.make("12a4", now: Self.t0) == nil)
        #expect(KidsPin.make("123", now: Self.t0) == nil)
        let other = try #require(KidsPin.make("1234", now: Self.t0))
        #expect(other.salt != pin.salt, "a fresh random salt each time")
    }

    @Test func savedInTheMainProfileAsSaltHashAndDate() throws {
        let salt = Data(repeating: 7, count: 16)
        let pin = try #require(KidsPin.make("1234", now: Self.t0, salt: salt))
        var main = Profile(name: "Alex", icon: .popcorn, isMain: true, settings: AppSettings.defaults.personal, now: Self.t0)
        main.kidsPin = pin
        let data = try ProfileFile.encode(main)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let stored = try #require(object["kidsPin"] as? [String: String])
        #expect(Set(stored.keys) == ["salt", "hash", "at"])
        #expect(stored["salt"] == salt.base64EncodedString())
        #expect(stored["hash"] == pin.hash.base64EncodedString())
        #expect(stored["at"] == "2027-01-15T08:00:00.000Z")
        let read = try ProfileFile.decode(data)
        #expect(read.kidsPin == pin)
        #expect(read.kidsPin?.matches("1234") == true)
    }

    @Test func newestPinWinsOnMerge() throws {
        var a = Profile(name: "Alex", icon: .popcorn, isMain: true, settings: AppSettings.defaults.personal, now: Self.t0)
        var b = a
        a.kidsPin = KidsPin.make("1111", now: Self.t0)
        b.kidsPin = KidsPin.make("2222", now: Self.t0.addingTimeInterval(10))
        #expect(Profile.merged(a, b, now: Self.t0).kidsPin?.matches("2222") == true)
        #expect(Profile.merged(b, a, now: Self.t0).kidsPin?.matches("2222") == true)
        b.kidsPin = nil
        #expect(Profile.merged(a, b, now: Self.t0).kidsPin?.matches("1111") == true, "none never wins over one")
    }

    @Test func fiveWrongInARowLockForSixtySeconds() {
        var attempts = PinAttempts()
        for _ in 0..<4 { attempts.record(correct: false, now: Self.t0) }
        #expect(attempts.lockedFor(now: Self.t0) == nil)
        attempts.record(correct: false, now: Self.t0)
        #expect(attempts.lockedFor(now: Self.t0) == 60)
        #expect(attempts.lockedFor(now: Self.t0.addingTimeInterval(59)) == 1)
        #expect(attempts.lockedFor(now: Self.t0.addingTimeInterval(60)) == nil)
        // After the wait, five more tries.
        for _ in 0..<4 { attempts.record(correct: false, now: Self.t0.addingTimeInterval(61)) }
        #expect(attempts.lockedFor(now: Self.t0.addingTimeInterval(61)) == nil)
    }

    @Test func aRightPinStartsCountingAgain() {
        var attempts = PinAttempts()
        for _ in 0..<4 { attempts.record(correct: false, now: Self.t0) }
        attempts.record(correct: true, now: Self.t0)
        attempts.record(correct: false, now: Self.t0)
        #expect(attempts.lockedFor(now: Self.t0) == nil)
        #expect(attempts.wrongInARow == 1)
    }

    @Test func theLockSurvivesARelaunch() {
        let defaults = UserDefaults(suiteName: "amdb.test.\(UUID().uuidString)")!
        var attempts = PinAttempts()
        for _ in 0..<5 { attempts.record(correct: false, now: Self.t0) }
        attempts.save(to: defaults)
        #expect(PinAttempts.load(from: defaults).lockedFor(now: Self.t0.addingTimeInterval(30)) == 30)
    }
}
