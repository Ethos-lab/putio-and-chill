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

    @Test func aClearedPinIsSavedMergesAndReadsAsNone() throws {
        var a = Profile(name: "Alex", icon: .popcorn, isMain: true, settings: AppSettings.defaults.personal, now: Self.t0)
        var b = a
        a.kidsPin = KidsPin.make("1111", now: Self.t0)
        b.kidsPin = .cleared(at: Self.t0.addingTimeInterval(10))
        #expect(b.kidsPin?.isCleared == true)
        #expect(!b.hasKidsPin)
        #expect(!b.kidsPinMatches("1111"))
        // Same shape on disk as a PIN (an older build reads it), with nothing in it.
        let object = try #require(try JSONSerialization.jsonObject(with: ProfileFile.encode(b)) as? [String: Any])
        let stored = try #require(object["kidsPin"] as? [String: String])
        #expect(stored["salt"] == "" && stored["hash"] == "")
        #expect(try ProfileFile.decode(ProfileFile.encode(b)).hasKidsPin == false)
        // The newer clear wins over the older PIN, both ways; a PIN set after the clear wins over it.
        #expect(!Profile.merged(a, b, now: Self.t0).hasKidsPin)
        #expect(!Profile.merged(b, a, now: Self.t0).hasKidsPin)
        a.kidsPin = KidsPin.make("2222", now: Self.t0.addingTimeInterval(20))
        #expect(Profile.merged(b, a, now: Self.t0).kidsPinMatches("2222"))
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
        let suite = "amdb.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var attempts = PinAttempts()
        for _ in 0..<5 { attempts.record(correct: false, now: Self.t0) }
        attempts.save(to: defaults)
        #expect(PinAttempts.load(from: defaults).lockedFor(now: Self.t0.addingTimeInterval(30)) == 30)
    }

    @Test func aFifthWrongTryAfterTheLockExpiresLocksAgain() {
        var attempts = PinAttempts()
        for _ in 0..<5 { attempts.record(correct: false, now: Self.t0) }
        let later = Self.t0.addingTimeInterval(61)
        for _ in 0..<5 { attempts.record(correct: false, now: later) }
        #expect(attempts.lockedFor(now: later) == 60)
    }

    @Test func theLockNeverOutlastsSixtySecondsWhenTheClockMovesBack() {
        var attempts = PinAttempts()
        for _ in 0..<5 { attempts.record(correct: false, now: Self.t0) }
        // A lock further ahead than the lockout is from a clock that moved back: no lock, and tries count again.
        let dayBefore = Self.t0.addingTimeInterval(-86_400)
        #expect(attempts.lockedFor(now: dayBefore) == nil)
        for _ in 0..<4 { attempts.record(correct: false, now: dayBefore) }
        #expect(attempts.lockedFor(now: dayBefore) == nil)
        attempts.record(correct: false, now: dayBefore)
        #expect(attempts.lockedFor(now: dayBefore) == 60)
    }

    @Test func wrongTriesDuringTheLockDoNotCount() {
        var attempts = PinAttempts()
        for _ in 0..<5 { attempts.record(correct: false, now: Self.t0) }
        for _ in 0..<10 { attempts.record(correct: false, now: Self.t0.addingTimeInterval(10)) }
        #expect(attempts.wrongInARow == 0)
        #expect(attempts.lockedFor(now: Self.t0.addingTimeInterval(60)) == nil)
        for _ in 0..<4 { attempts.record(correct: false, now: Self.t0.addingTimeInterval(61)) }
        #expect(attempts.lockedFor(now: Self.t0.addingTimeInterval(61)) == nil)
    }

    @Test func aHashOrSaltOfTheWrongSizeNeverMatches() throws {
        let pin = try #require(KidsPin.make("1234", now: Self.t0))
        #expect(pin.matches("1234"))
        var short = pin; short.hash = pin.hash.prefix(8)
        var long = pin; long.hash = pin.hash + Data([1])
        var shortSalt = pin; shortSalt.salt = pin.salt.prefix(8)
        var longSalt = pin; longSalt.salt = pin.salt + Data([1])
        for bad in [short, long, shortSalt, longSalt] { #expect(!bad.matches("1234")) }
    }

    @Test func mergingKeepsKidsNilOnTheMainProfile() {
        var a = Profile(name: "Alex", icon: .popcorn, isMain: true, settings: AppSettings.defaults.personal, now: Self.t0)
        var b = a
        b.kids = KidsInfo(birthYear: 2018, birthMonth: 3)
        b.identityAt = Self.t0.addingTimeInterval(5)
        #expect(Profile.merged(a, b, now: Self.t0).kids == nil)
        a.kids = nil
        #expect(Profile.merged(b, a, now: Self.t0).kids == nil)
    }

    @Test func anUnreadableKidsIsKeptAndCountsAsKidsAgedZero() throws {
        let kid = Profile(name: "Sam", icon: .star, isMain: false, settings: AppSettings.defaults.personal, now: Self.t0)
        var object = try #require(try JSONSerialization.jsonObject(with: ProfileFile.encode(kid)) as? [String: Any])
        object["kids"] = ["birthYear": "twenty-eighteen", "future": [1, 2]] as [String: Any]
        let read = try ProfileFile.decode(JSONSerialization.data(withJSONObject: object))
        #expect(read.kids == nil)
        #expect(read.isKids)
        #expect(read.kidsAge(on: Self.t0) == 0)
        let written = try #require(try JSONSerialization.jsonObject(with: ProfileFile.encode(read)) as? [String: Any])
        let kept = try #require(written["kids"] as? [String: Any])
        #expect(kept["birthYear"] as? String == "twenty-eighteen")
        #expect(kept["future"] as? [Int] == [1, 2])
        #expect(!kid.isKids)
    }

    @Test func anUnreadablePinIsKeptAndMatchesNothing() throws {
        let main = Profile(name: "Alex", icon: .popcorn, isMain: true, settings: AppSettings.defaults.personal, now: Self.t0)
        var object = try #require(try JSONSerialization.jsonObject(with: ProfileFile.encode(main)) as? [String: Any])
        object["kidsPin"] = ["scheme": "argon2", "blob": "xyz"]
        let read = try ProfileFile.decode(JSONSerialization.data(withJSONObject: object))
        #expect(read.kidsPin == nil)
        #expect(read.hasKidsPin)
        #expect(!read.kidsPinMatches("1234"))
        let written = try #require(try JSONSerialization.jsonObject(with: ProfileFile.encode(read)) as? [String: Any])
        #expect((written["kidsPin"] as? [String: String])?["scheme"] == "argon2")
        // A newer PIN set here replaces it.
        var replaced = read
        replaced.kidsPin = KidsPin.make("1234", now: Self.t0)
        let again = try ProfileFile.decode(ProfileFile.encode(replaced))
        #expect(again.kidsPinMatches("1234"))
        #expect(again.unreadKidsPin == nil)
    }

    @Test func aPinOnANormalProfileIsNotReadOrWritten() throws {
        var other = Profile(name: "Sam", icon: .star, isMain: false, settings: AppSettings.defaults.personal, now: Self.t0)
        other.kidsPin = KidsPin.make("1234", now: Self.t0)
        let object = try #require(try JSONSerialization.jsonObject(with: ProfileFile.encode(other)) as? [String: Any])
        #expect(object["kidsPin"] == nil)
        var asMain = other; asMain.isMain = true
        let mainObject = try #require(try JSONSerialization.jsonObject(with: ProfileFile.encode(asMain)) as? [String: Any])
        var withPin = object
        withPin["kidsPin"] = mainObject["kidsPin"]
        let read = try ProfileFile.decode(JSONSerialization.data(withJSONObject: withPin))
        #expect(read.kidsPin == nil)
        #expect(Profile.merged(other, other, now: Self.t0).kidsPin == nil)
    }
}
