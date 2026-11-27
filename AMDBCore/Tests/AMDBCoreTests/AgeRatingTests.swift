import Foundation
import Testing
@testable import AMDBCore

@Suite struct AgeRatingTests {
    typealias R = AgeRating.Release

    @Test func moviePrefersTheatricalThenLimitedThenAny() {
        #expect(AgeRating.movie(["US": [R(type: 4, certification: "PG"), R(type: 2, certification: "PG-13"),
                                        R(type: 3, certification: "R")]], region: "US")
                == AgeRating(certification: "R", country: "US"))
        #expect(AgeRating.movie(["US": [R(type: 4, certification: "PG"), R(type: 2, certification: "PG-13")]], region: "US")
                == AgeRating(certification: "PG-13", country: "US"))
        #expect(AgeRating.movie(["US": [R(type: 5, certification: "PG")]], region: "US")
                == AgeRating(certification: "PG", country: "US"))
        // Empty certifications don't count, even on the theatrical release.
        #expect(AgeRating.movie(["US": [R(type: 3, certification: " "), R(type: 4, certification: "PG")]], region: "US")
                == AgeRating(certification: "PG", country: "US"))
    }

    @Test func movieUsesTheRegionElseTheUS() {
        let releases = ["GB": [R(type: 3, certification: "12A")], "US": [R(type: 3, certification: "PG-13")],
                        "FR": [R(type: 3, certification: "")]]
        #expect(AgeRating.movie(releases, region: "GB") == AgeRating(certification: "12A", country: "GB"))
        #expect(AgeRating.movie(releases, region: "gb") == AgeRating(certification: "12A", country: "GB"))
        #expect(AgeRating.movie(releases, region: "FR") == AgeRating(certification: "PG-13", country: "US"))
        #expect(AgeRating.movie(releases, region: nil) == AgeRating(certification: "PG-13", country: "US"))
        #expect(AgeRating.movie(["DE": [R(type: 3, certification: "12")]], region: "JP") == nil)
        #expect(AgeRating.movie([:], region: "US") == nil)
    }

    @Test func showUsesTheRegionElseTheUS() {
        let ratings = ["DE": "12", "US": "TV-14", "NL": ""]
        #expect(AgeRating.show(ratings, region: "DE") == AgeRating(certification: "12", country: "DE"))
        #expect(AgeRating.show(ratings, region: "JP") == AgeRating(certification: "TV-14", country: "US"))
        #expect(AgeRating.show(ratings, region: "NL") == AgeRating(certification: "TV-14", country: "US"))
        #expect(AgeRating.show(["US": ""], region: "US") == nil)
    }

    @Test func certificationIsTrimmedAndCountryUppercased() {
        let rating = AgeRating(certification: " PG-13 ", country: "us")
        #expect(rating.certification == "PG-13")
        #expect(rating.country == "US")
    }
}
