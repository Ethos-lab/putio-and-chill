import AMDBCore
import Foundation

/// A Kids profile's child: born in this month and year. Nothing else about them is kept.
public struct KidsInfo: Codable, Sendable, Equatable {
    public var birthYear: Int
    /// 1–12.
    public var birthMonth: Int

    public init(birthYear: Int, birthMonth: Int) {
        self.birthYear = birthYear
        self.birthMonth = min(max(birthMonth, 1), 12)
    }

    enum CodingKeys: String, CodingKey { case birthYear, birthMonth }

    /// A month this build can't read (or none) is January; a missing year fails (the profile then reads as ordinary).
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(birthYear: try c.decode(Int.self, forKey: .birthYear),
                  birthMonth: (try? c.decodeIfPresent(Int.self, forKey: .birthMonth)) ?? 1)
    }

    /// Whole years from the first of the birth month to `date` (0 before then). Recomputed each time, so what a Kids
    /// profile may see grows with the child.
    public func age(on date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> Int {
        guard let born = calendar.date(from: DateComponents(year: birthYear, month: birthMonth, day: 1)) else { return 0 }
        return max(0, calendar.dateComponents([.year], from: born, to: date).year ?? 0)
    }

    /// The birth years the editor offers: this year back to 17 years ago.
    public static func birthYears(now: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> [Int] {
        let year = calendar.component(.year, from: now)
        return Array(stride(from: year, through: year - 17, by: -1))
    }
}

/// What a Kids profile may see: a title whose certification's minimum age is at most the child's age. A title with no
/// rating, or one this doesn't understand, is never allowed.
public enum KidsFilter {
    /// Minimum age per certification, per country (codes uppercase).
    static let tables: [String: [String: Int]] = [
        "US": ["G": 0, "PG": 8, "PG-13": 13, "R": 17, "NC-17": 18,
               "TV-Y": 0, "TV-G": 0, "TV-Y7": 7, "TV-PG": 8, "TV-14": 14, "TV-MA": 17],
        "GB": ["U": 0, "PG": 8, "12A": 12, "12": 12, "15": 15, "18": 18, "R18": 18],
        "AU": ["G": 0, "PG": 8, "M": 15, "MA15+": 15, "R18+": 18, "X18+": 18],
        "FR": ["U": 0, "TP": 0, "10": 10, "12": 12, "16": 16, "18": 18],
        "NL": ["AL": 0, "6": 6, "9": 9, "12": 12, "14": 14, "16": 16, "18": 18],
        "CA": ["G": 0, "PG": 8, "14A": 14, "18A": 18, "R": 18, "A": 18],
        // Letter-only codes elsewhere (codes with a number go by it: R13, VM14, PG12, FSK 12).
        "IE": ["G": 0, "PG": 8],
        "NZ": ["G": 0, "PG": 8, "M": 16],
        "ES": ["A": 0, "APTA": 0, "TP": 0],
        "IT": ["T": 0],
        "BR": ["L": 0],
        "JP": ["G": 0],
        "SE": ["BTL": 0],
        "DK": ["A": 0],
        "NO": ["A": 0],
        "IN": ["U": 0, "UA": 12, "U/A": 12, "A": 18],
        "KR": ["ALL": 0],
    ]

    /// Never allowed, whatever they contain.
    static let unrated: Set<String> = ["", "NR", "UNRATED", "NOT RATED"]

    /// The youngest age the rating allows; nil when unknown.
    public static func minimumAge(for rating: AgeRating) -> Int? {
        let code = rating.certification.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !unrated.contains(code) else { return nil }
        if let age = tables[rating.country.uppercased()]?[code] { return age }
        return leadingNumber(code)
    }

    /// The first run of digits ("FSK 12" → 12, "16+" → 16); nil when there is none.
    static func leadingNumber(_ code: String) -> Int? {
        let digits = code.drop { !($0.isASCII && $0.isNumber) }.prefix { $0.isASCII && $0.isNumber }
        return digits.isEmpty ? nil : Int(digits)
    }

    public static func allows(rating: AgeRating?, age: Int) -> Bool {
        guard let rating, let minimum = minimumAge(for: rating) else { return false }
        return age >= minimum
    }
}
