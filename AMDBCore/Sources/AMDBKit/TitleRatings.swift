import AMDBCore
import Foundation

/// A profile's own rating of a movie or an episode, 1–10, or nil when it was cleared. A clear is kept (dated) so an
/// older copy of the profile can't bring the rating back (`TitleRatings.merged`). In the profile file:
/// `{"v": 8, "at": "2027-01-15T08:00:00.000Z"}`, or `"v": null` for a clear.
public struct TitleRating: Codable, Sendable, Equatable {
    public var value: Int?
    /// When it was rated or cleared (to the millisecond, as the file keeps it).
    public var at: Date

    public init(value: Int?, at: Date) { self.value = value; self.at = at }

    enum CodingKeys: String, CodingKey {
        case value = "v"
        case at
    }

    /// `v` must be there (a number 1–10, or null); `at` is a date as the coder writes it, or milliseconds since 1970.
    /// Anything else doesn't read (the profile keeps it as it was: `Profile.unreadRatings`).
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard c.contains(.value) else {
            throw DecodingError.keyNotFound(CodingKeys.value, .init(codingPath: c.codingPath, debugDescription: "No rating."))
        }
        let value = try c.decodeNil(forKey: .value) ? nil : try c.decode(Int.self, forKey: .value)
        if let value, !TitleRatings.values.contains(value) {
            throw DecodingError.dataCorruptedError(forKey: .value, in: c, debugDescription: "Not a rating from 1 to 10: \(value)")
        }
        self.value = value
        if let date = try? c.decode(Date.self, forKey: .at) {
            at = date
        } else {
            at = Date(timeIntervalSince1970: try c.decode(Double.self, forKey: .at) / 1000)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let value { try c.encode(value, forKey: .value) } else { try c.encodeNil(forKey: .value) }
        try c.encode(at, forKey: .at)
    }
}

/// A profile's ratings per title (`Profile.ratings`), keyed as `seen` is (`TitleMarks.key`): `m:<tmdb id>`,
/// `e:<tmdb id>:<season>:<episode>`.
public enum TitleRatings {
    /// The ratings there are.
    public static let values = 1...10

    /// The newest rating per title (`wins`). Clears are kept: they're what stops an older copy's rating.
    public static func merged(_ a: [String: TitleRating], _ b: [String: TitleRating]) -> [String: TitleRating] {
        a.merging(b) { x, y in wins(y, over: x) ? y : x }
    }

    /// Whether `new` replaces `current`: it's newer; from the same millisecond a clear wins, and of two ratings the
    /// higher one, so every merge picks the same whichever copy comes first.
    static func wins(_ new: TitleRating, over current: TitleRating?) -> Bool {
        guard let current else { return true }
        guard new.at == current.at else { return new.at > current.at }
        switch (new.value, current.value) {
        case (nil, _): return current.value != nil
        case (_, nil): return false
        case let (n?, c?): return n > c
        }
    }
}

/// One rating of a file's `ratings`, or nil when this build can't read it.
struct LenientRating: Decodable {
    let rating: TitleRating?
    init(from decoder: any Decoder) throws { rating = try? TitleRating(from: decoder) }
}

/// The ratings of the profile the app holds, kept on the device (`LocalState.heldRatings`) so they show at launch
/// before put.io is read. Read back only while the app holds that same profile of that same put.io account.
public struct HeldRatings: Codable, Sendable, Equatable {
    /// Whose they are (nil: the account's before any profile).
    public var profileID: String?
    public var ratings: [String: TitleRating]
    /// The put.io account they're of (`AppModel.profilesAccountKey`); nil in a copy that didn't say (never read back).
    public var account: String?

    public init(profileID: String?, ratings: [String: TitleRating], account: String? = nil) {
        self.profileID = profileID; self.ratings = ratings; self.account = account
    }
}
