import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

@Suite struct KidsFilterTests {
    @Test(arguments: [
        ("US", "G", 0), ("US", "PG", 8), ("US", "PG-13", 13), ("US", "R", 17), ("US", "NC-17", 18),
        ("US", "TV-Y", 0), ("US", "TV-G", 0), ("US", "TV-Y7", 7), ("US", "TV-PG", 8), ("US", "TV-14", 14), ("US", "TV-MA", 17),
        ("GB", "U", 0), ("GB", "PG", 8), ("GB", "12A", 12), ("GB", "12", 12), ("GB", "15", 15), ("GB", "18", 18), ("GB", "R18", 18),
        ("AU", "G", 0), ("AU", "PG", 8), ("AU", "M", 15), ("AU", "MA15+", 15), ("AU", "R18+", 18), ("AU", "X18+", 18),
        ("FR", "U", 0), ("FR", "TP", 0), ("FR", "10", 10), ("FR", "12", 12), ("FR", "16", 16), ("FR", "18", 18),
        ("NL", "AL", 0), ("NL", "6", 6), ("NL", "9", 9), ("NL", "12", 12), ("NL", "14", 14), ("NL", "16", 16), ("NL", "18", 18),
        ("CA", "G", 0), ("CA", "PG", 8), ("CA", "14A", 14), ("CA", "18A", 18), ("CA", "R", 18), ("CA", "A", 18),
        // Any other code: its leading number.
        ("DE", "FSK 12", 12), ("DE", "16+", 16), ("DE", "0", 0), ("XX", "L", -1), ("US", "pg-13", 13), ("US", "TV-Y7-FV", 7),
    ])
    func minimumAge(country: String, code: String, age: Int) {
        let found = KidsFilter.minimumAge(for: AgeRating(certification: code, country: country))
        #expect(found == (age < 0 ? nil : age), "\(country) \(code)")
    }

    @Test(arguments: ["NR", "Unrated", "", "  ", "Not Rated", "Banned"])
    func unknownIsNeverAllowed(code: String) {
        let rating = AgeRating(certification: code, country: "US")
        #expect(KidsFilter.minimumAge(for: rating) == nil)
        #expect(!KidsFilter.allows(rating: rating, age: 17))
    }

    @Test func allowsFromTheMinimumAge() {
        let pg = AgeRating(certification: "PG", country: "US")
        #expect(KidsFilter.allows(rating: pg, age: 8))
        #expect(!KidsFilter.allows(rating: pg, age: 7))
        #expect(!KidsFilter.allows(rating: nil, age: 17))
        // A table belongs to its country: "PG" in Ireland is neither in a table nor a number.
        #expect(!KidsFilter.allows(rating: AgeRating(certification: "PG", country: "XX"), age: 17))
    }
}

@Suite struct KidsInfoTests {
    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        utc.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    @Test func ageCountsWholeYearsFromTheFirstOfTheBirthMonth() {
        let kid = KidsInfo(birthYear: 2018, birthMonth: 6)
        #expect(kid.age(on: Self.day(2026, 5, 31), calendar: Self.utc) == 7)
        #expect(kid.age(on: Self.day(2026, 6, 1), calendar: Self.utc) == 8)
        #expect(kid.age(on: Self.day(2018, 3, 1), calendar: Self.utc) == 0, "not born yet reads as 0")
    }

    @Test func monthIsClampedAndDecodingIsLenient() throws {
        #expect(KidsInfo(birthYear: 2018, birthMonth: 13).birthMonth == 12)
        #expect(KidsInfo(birthYear: 2018, birthMonth: 0).birthMonth == 1)
        let read = try JSONDecoder().decode(KidsInfo.self, from: Data(#"{"birthYear":2017}"#.utf8))
        #expect(read == KidsInfo(birthYear: 2017, birthMonth: 1))
    }

    @Test func birthYearsGoBackSeventeenYears() {
        let years = KidsInfo.birthYears(now: Self.day(2026, 11, 27), calendar: Self.utc)
        #expect(years.first == 2026)
        #expect(years.last == 2009)
        #expect(years.count == 18)
    }

    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    static func profile(isMain: Bool = false) -> Profile {
        Profile(name: isMain ? "Alex" : "Mia", icon: .paw, isMain: isMain, settings: AppSettings.defaults.personal, now: t0)
    }

    @Test func kidsRoundTripsInTheProfileFile() throws {
        var mia = Self.profile()
        mia.kids = KidsInfo(birthYear: 2016, birthMonth: 3)
        let data = try ProfileFile.encode(mia)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((object["kids"] as? [String: Int]) == ["birthYear": 2016, "birthMonth": 3])
        #expect(try ProfileFile.decode(data).kids == mia.kids)
    }

    @Test func unreadableKidsAndAMainKidsProfileReadAsOrdinary() throws {
        var main = Self.profile(isMain: true)
        main.kids = KidsInfo(birthYear: 2016, birthMonth: 3)
        #expect(try ProfileFile.decode(ProfileFile.encode(main)).kids == nil, "the main profile is never a Kids profile")

        var object = try #require(try JSONSerialization.jsonObject(with: ProfileFile.encode(Self.profile())) as? [String: Any])
        object["kids"] = "not an object"
        let read = try ProfileFile.decode(JSONSerialization.data(withJSONObject: object))
        #expect(read.kids == nil)
        #expect(read.name == "Mia")
    }

    @Test func kidsFollowsTheNewestIdentity() {
        var a = Self.profile()
        a.kids = KidsInfo(birthYear: 2016, birthMonth: 3)
        var b = a
        b.kids = nil
        b.identityAt = Self.t0.addingTimeInterval(5)
        #expect(Profile.merged(a, b, now: Self.t0).kids == nil)
        #expect(Profile.merged(b, a, now: Self.t0).kids == nil)
        b.identityAt = Self.t0.addingTimeInterval(-5)
        #expect(Profile.merged(a, b, now: Self.t0).kids == a.kids)
    }
}

@Test func moreCountriesLetterCodes() {
    func age(_ code: String, _ country: String) -> Int? { KidsFilter.minimumAge(for: AgeRating(certification: code, country: country)) }
    #expect(age("G", "IE") == 0 && age("PG", "IE") == 8 && age("12A", "IE") == 12 && age("15A", "IE") == 15)
    #expect(age("PG", "NZ") == 8 && age("M", "NZ") == 16 && age("R13", "NZ") == 13)
    #expect(age("A", "ES") == 0 && age("7", "ES") == 7)
    #expect(age("T", "IT") == 0 && age("VM14", "IT") == 14)
    #expect(age("L", "BR") == 0 && age("10", "BR") == 10)
    #expect(age("G", "JP") == 0 && age("PG12", "JP") == 12 && age("R15+", "JP") == 15)
    #expect(age("Btl", "SE") == 0 && age("A", "DK") == 0 && age("A", "NO") == 0)
    #expect(age("U", "IN") == 0 && age("UA", "IN") == 12 && age("A", "IN") == 18)
    #expect(age("ALL", "KR") == 0)
    #expect(age("A", "IT") == nil, "a letter code not in a country's table stays unknown")
}
