import Foundation

/// A title's age rating as its country's board gives it ("PG-13" in the US), from TMDB's `release_dates` (movies) or
/// `content_ratings` (shows). Shown on title pages; Kids profiles filter by it (`KidsFilter`).
public struct AgeRating: Sendable, Hashable, Codable {
    /// As TMDB gives it, trimmed ("PG-13", "TV-MA", "12A", "FSK 12").
    public let certification: String
    /// ISO 3166-1, uppercase ("US").
    public let country: String

    public init(certification: String, country: String) {
        self.certification = certification.trimmingCharacters(in: .whitespacesAndNewlines)
        self.country = country.uppercased()
    }

    /// One release of a movie in one country (TMDB `release_dates[].type`: 1 premiere, 2 limited, 3 theatrical,
    /// 4 digital, 5 physical, 6 TV).
    public struct Release: Sendable, Hashable {
        public let type: Int
        public let certification: String
        public init(type: Int, certification: String) { self.type = type; self.certification = certification }
    }

    /// The countries tried, in order: the device's region, then the US.
    static func countries(region: String?) -> [String] {
        var order: [String] = []
        if let region = region?.uppercased(), !region.isEmpty { order.append(region) }
        if !order.contains("US") { order.append("US") }
        return order
    }

    /// A movie's rating for `region`, else the US one, else nil. Within a country: the theatrical release's (type 3),
    /// then a limited one's (type 2), then any, skipping empty certifications.
    public static func movie(_ releases: [String: [Release]], region: String?) -> AgeRating? {
        let byCountry = Dictionary(releases.map { ($0.key.uppercased(), $0.value) }, uniquingKeysWith: +)
        for country in countries(region: region) {
            let rated = (byCountry[country] ?? []).filter {
                !$0.certification.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if let best = rated.first(where: { $0.type == 3 }) ?? rated.first(where: { $0.type == 2 }) ?? rated.first {
                return AgeRating(certification: best.certification, country: country)
            }
        }
        return nil
    }

    /// A show's rating for `region`, else the US one, else nil. Empty ratings don't count.
    public static func show(_ ratings: [String: String], region: String?) -> AgeRating? {
        let byCountry = Dictionary(ratings.map { ($0.key.uppercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        for country in countries(region: region) {
            if let rating = byCountry[country], !rating.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return AgeRating(certification: rating, country: country)
            }
        }
        return nil
    }
}

/// TMDB `movie/{id}/release_dates`, or `release_dates` appended to a movie's details (snake-case decoder).
struct ReleaseDatesRaw: Decodable {
    struct Country: Decodable { let iso31661: String?; let releaseDates: [Release]? }
    struct Release: Decodable { let certification: String?; let type: Int? }
    let results: [Country]?

    var releases: [String: [AgeRating.Release]] {
        Dictionary((results ?? []).compactMap { country in
            country.iso31661.map { ($0, (country.releaseDates ?? []).map {
                AgeRating.Release(type: $0.type ?? 0, certification: $0.certification ?? "")
            }) }
        }, uniquingKeysWith: +)
    }
}

/// TMDB `tv/{id}/content_ratings`, or `content_ratings` appended to a show's details (snake-case decoder).
struct ContentRatingsRaw: Decodable {
    struct Country: Decodable { let iso31661: String?; let rating: String? }
    let results: [Country]?

    var ratings: [String: String] {
        Dictionary((results ?? []).compactMap { country in country.iso31661.flatMap { code in country.rating.map { (code, $0) } } },
                   uniquingKeysWith: { first, _ in first })
    }
}
