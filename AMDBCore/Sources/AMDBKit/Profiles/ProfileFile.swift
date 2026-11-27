import Foundation

/// A profile's JSON file in put.io. Fields this build doesn't know (a newer build's) are kept in `Profile.extra` (and
/// unknown settings in `PersonalSettings.extra`) and written back, so an older build never strips them.
///
/// Version 1 is out in the world: a later format must stay readable by this build (add fields, never rename, remove or
/// change the type of one it reads), or its copies get skipped here and an older device stops seeing that profile.
public enum ProfileFile {
    /// Larger files aren't read (a profile is far smaller; anything bigger isn't one of ours).
    public static let maxBytes: Int64 = 5_000_000

    public static func encode(_ profile: Profile) throws -> Data {
        let data = try encoder.encode(profile)
        let unknown = try fields(profile.extra)
        let unknownSettings = try fields(profile.settings.extra)
        let unreadSeen = try fields(profile.unreadSeen)
        let unreadRatings = try fields(profile.unreadRatings)
        let keptKids = profile.isMain || profile.kids != nil ? nil : profile.unreadKids
        let keptPin = profile.isMain && profile.kidsPin == nil ? profile.unreadKidsPin : nil
        guard !unknown.isEmpty || !unknownSettings.isEmpty || !unreadSeen.isEmpty || !unreadRatings.isEmpty
                || keptKids != nil || keptPin != nil,
              var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return data }
        if let keptKids { object[Profile.CodingKeys.kids.stringValue] = try JSONSerialization.jsonObject(with: keptKids, options: .fragmentsAllowed) }
        if let keptPin { object[Profile.CodingKeys.kidsPin.stringValue] = try JSONSerialization.jsonObject(with: keptPin, options: .fragmentsAllowed) }
        for (key, value) in unknown where object[key] == nil { object[key] = value }
        // This build's own mark or rating of a title replaces one it couldn't read.
        for (field, unread) in [(Profile.CodingKeys.seen, unreadSeen), (.ratings, unreadRatings)] where !unread.isEmpty {
            var entries = object[field.stringValue] as? [String: Any] ?? [:]
            for (key, value) in unread where entries[key] == nil { entries[key] = value }
            object[field.stringValue] = entries
        }
        if !unknownSettings.isEmpty, var settings = object["settings"] as? [String: Any] {
            for (key, value) in unknownSettings where settings[key] == nil { settings[key] = value }
            object["settings"] = settings
        }
        return try JSONSerialization.data(withJSONObject: object, options: options)
    }

    public static func decode(_ data: Data) throws -> Profile {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "A profile file is a JSON object."))
        }
        var profile = try decoder.decode(Profile.self, from: data)
        profile.extra = try unknownFields(of: object, known: Profile.CodingKeys.allCases.map(\.stringValue))
        if let settings = object["settings"] as? [String: Any] {
            profile.settings.extra = try unknownFields(of: settings, known: PersonalSettings.CodingKeys.allCases.map(\.stringValue))
        }
        if let seen = object[Profile.CodingKeys.seen.stringValue] as? [String: Any] {
            let unread = seen.filter { profile.watch.titles[$0.key] == nil }
            profile.unreadSeen = unread.isEmpty ? nil : try JSONSerialization.data(withJSONObject: unread, options: options)
        }
        if let ratings = object[Profile.CodingKeys.ratings.stringValue] as? [String: Any] {
            let unread = ratings.filter { profile.ratings[$0.key] == nil }
            profile.unreadRatings = unread.isEmpty ? nil : try JSONSerialization.data(withJSONObject: unread, options: options)
        }
        // A `kids` or `kidsPin` that is there but unreadable is kept as it was (and a Kids profile aged 0 meanwhile).
        let raw = { (key: Profile.CodingKeys) -> Data? in
            guard let value = object[key.stringValue], !(value is NSNull) else { return nil }
            return try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
        }
        if !profile.isMain, profile.kids == nil { profile.unreadKids = raw(.kids) }
        if profile.isMain, profile.kidsPin == nil { profile.unreadKidsPin = raw(.kidsPin) }
        return profile
    }

    /// Two JSON objects of fields as one (`a`'s value for a key both have); nil when there are none.
    static func union(_ a: Data?, _ b: Data?) -> Data? {
        guard let b else { return a }
        guard let a else { return b }
        guard let x = try? fields(a), let y = try? fields(b) else { return a }
        return try? JSONSerialization.data(withJSONObject: x.merging(y) { kept, _ in kept }, options: options)
    }

    /// The keys of `object` this build doesn't know, as a JSON object (nil: none).
    private static func unknownFields(of object: [String: Any], known: [String]) throws -> Data? {
        let known = Set(known)
        let unknown = object.filter { !known.contains($0.key) }
        return unknown.isEmpty ? nil : try JSONSerialization.data(withJSONObject: unknown, options: options)
    }

    private static func fields(_ extra: Data?) throws -> [String: Any] {
        guard let extra else { return [:] }
        return try JSONSerialization.jsonObject(with: extra) as? [String: Any] ?? [:]
    }

    /// Sorted keys and plain slashes: the file stays readable, and the same profile is always the same bytes.
    private static let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]

    // ISO 8601 in UTC with exactly three fraction digits, built from whole milliseconds rather than by
    // `ISO8601FormatStyle`'s fraction (which reads back a millisecond early about half the time): a date read from a
    // file writes back the same text, so copies compare equal after any number of round trips.

    /// `date` as a file writes it: `2027-01-15T08:00:00.123Z` (rounded to the millisecond).
    static func string(from date: Date) -> String {
        let ms = Int64((date.timeIntervalSince1970 * 1000).rounded())
        let seconds = ms >= 0 ? ms / 1000 : (ms - 999) / 1000
        let fraction = ms - seconds * 1000
        let whole = Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(wholeSeconds)
        let digits = String(fraction)
        return "\(whole.dropLast()).\(String(repeating: "0", count: 3 - digits.count))\(digits)Z"
    }

    /// A file's date: any number of fraction digits (or none), `Z` or an offset.
    static func date(from text: String) -> Date? {
        var whole = text
        var fraction = ""
        if let dot = text.firstIndex(of: ".") {
            let digits = text[text.index(after: dot)...].prefix { $0.isASCII && $0.isNumber }
            guard !digits.isEmpty else { return nil }
            fraction = String(digits)
            whole = String(text[..<dot]) + String(text[digits.endIndex...])
        }
        guard let date = try? wholeSeconds.parse(whole) else { return nil }
        let seconds = Int64(date.timeIntervalSince1970.rounded())
        if fraction.count == 3, let ms = Int64(fraction) {
            // Exact: the same milliseconds `string(from:)` writes.
            return Date(timeIntervalSince1970: TimeInterval(seconds * 1000 + ms) / 1000)
        }
        return Date(timeIntervalSince1970: TimeInterval(seconds) + (fraction.isEmpty ? 0 : Double("0." + fraction) ?? 0))
    }

    /// `date` as it reads back from a file (to the millisecond).
    static func rounded(_ date: Date) -> Date { Self.date(from: string(from: date)) ?? date }

    private static let wholeSeconds = Date.ISO8601FormatStyle()

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(string(from: date))
        }
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = date(from: text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date: \(text)")
            }
            return date
        }
        return decoder
    }
}

// MARK: - Codable

// put.io file IDs key several maps; JSON would write `[Int64: …]` as a flat array of keys and values, so they're
// written as objects with decimal-string keys instead.
private extension KeyedEncodingContainer {
    mutating func encode<Value: Encodable>(fileIDs map: [Int64: Value], forKey key: Key) throws {
        try encode(Dictionary(uniqueKeysWithValues: map.map { (String($0.key), $0.value) }), forKey: key)
    }
}

private extension KeyedDecodingContainer {
    func decode<Value: Decodable>(fileIDs _: Value.Type, forKey key: Key) throws -> [Int64: Value] {
        let map = try decodeIfPresent([String: Value].self, forKey: key) ?? [:]
        return Dictionary(map.compactMap { key, value in Int64(key).map { ($0, value) } }) { first, _ in first }
    }
}

extension ProfileWatchState {
    enum CodingKeys: String, CodingKey { case positions, hiddenCards, log }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        positions = try c.decode(fileIDs: WatchProgress.self, forKey: .positions)
        hiddenCards = try c.decode(fileIDs: Int.self, forKey: .hiddenCards)
        log = try c.decodeIfPresent([WatchLogEntry].self, forKey: .log) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(fileIDs: positions, forKey: .positions)
        try c.encode(fileIDs: hiddenCards, forKey: .hiddenCards)
        try c.encode(log, forKey: .log)
    }
}

/// One mark of a file's `seen`, or nil when this build can't read it.
private struct LenientMark: Decodable {
    let mark: TitleMark?
    init(from decoder: any Decoder) throws { mark = try? TitleMark(from: decoder) }
}

extension Profile {
    /// Every top-level field this build knows; the rest of a file is `extra`.
    enum CodingKeys: String, CodingKey, CaseIterable {
        case version, id, name, picture, isMain, createdAt, identityAt, updatedAt, settings, settingsAt, watch, myList
        case followed, imdbLink, imdbLinkAt, recentSearches, subtitleChoices
        /// `watch.titles` (`ProfileWatchState`).
        case seen
        /// `ratings` (`TitleRatings`), added in build 55.
        case ratings
        /// Build 56.
        case kids, kidsPin
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.version
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        picture = try c.decode(ProfilePicture.self, forKey: .picture)
        isMain = try c.decodeIfPresent(Bool.self, forKey: .isMain) ?? false
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        identityAt = try c.decode(Date.self, forKey: .identityAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        settings = try c.decode(PersonalSettings.self, forKey: .settings)
        settingsAt = try c.decode(Date.self, forKey: .settingsAt)
        watch = try c.decodeIfPresent(ProfileWatchState.self, forKey: .watch) ?? ProfileWatchState()
        // A mark this build can't read (a newer build's) is skipped, not the whole profile (`ProfileFile` keeps it as
        // it was, in `unreadSeen`).
        let seen = (try? c.decodeIfPresent([String: LenientMark].self, forKey: .seen)).flatMap { $0 } ?? [:]
        watch.titles = seen.compactMapValues(\.mark)
        // Likewise per rating (`unreadRatings`); a `ratings` that isn't an object at all reads as none.
        let ratings = (try? c.decodeIfPresent([String: LenientRating].self, forKey: .ratings)).flatMap { $0 } ?? [:]
        self.ratings = ratings.compactMapValues(\.rating)
        // Added in build 56. Unreadable reads as none; the main profile is never a Kids profile.
        // (An unreadable one is kept by `ProfileFile.decode`.) The PIN is the main profile's alone.
        kids = isMain ? nil : (try? c.decodeIfPresent(KidsInfo.self, forKey: .kids)).flatMap { $0 }
        kidsPin = isMain ? (try? c.decodeIfPresent(KidsPin.self, forKey: .kidsPin)).flatMap { $0 } : nil
        unreadKids = nil
        unreadKidsPin = nil
        myList = try c.decodeIfPresent([MyListChange].self, forKey: .myList) ?? []
        followed = try c.decodeIfPresent([MyListChange].self, forKey: .followed) ?? []
        imdbLink = try c.decodeIfPresent(String.self, forKey: .imdbLink)
        imdbLinkAt = try c.decode(Date.self, forKey: .imdbLinkAt)
        recentSearches = try c.decodeIfPresent([String].self, forKey: .recentSearches) ?? []
        subtitleChoices = try c.decode(fileIDs: SubtitleChoice.self, forKey: .subtitleChoices)
        extra = nil
        unreadSeen = nil
        unreadRatings = nil
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(picture, forKey: .picture)
        try c.encode(isMain, forKey: .isMain)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(identityAt, forKey: .identityAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(settings, forKey: .settings)
        try c.encode(settingsAt, forKey: .settingsAt)
        try c.encode(watch, forKey: .watch)
        // (Marks this build couldn't read are added by `ProfileFile.encode`.)
        if !watch.titles.isEmpty { try c.encode(watch.titles, forKey: .seen) }
        // (Likewise ratings this build couldn't read.)
        if !ratings.isEmpty { try c.encode(ratings, forKey: .ratings) }
        try c.encodeIfPresent(isMain ? nil : kids, forKey: .kids)
        try c.encodeIfPresent(isMain ? kidsPin : nil, forKey: .kidsPin)
        try c.encode(myList, forKey: .myList)
        try c.encode(followed, forKey: .followed)
        try c.encodeIfPresent(imdbLink, forKey: .imdbLink)
        try c.encode(imdbLinkAt, forKey: .imdbLinkAt)
        try c.encode(recentSearches, forKey: .recentSearches)
        try c.encode(fileIDs: subtitleChoices, forKey: .subtitleChoices)
    }
}

// MARK: - Merge

extension Profile {
    /// Two copies of one profile (this device's and put.io's) as one: per item, newest wins. Ties keep `a`'s.
    public static func merged(_ a: Profile, _ b: Profile, now: Date) -> Profile {
        let (newer, older) = b.updatedAt > a.updatedAt ? (b, a) : (a, b)
        var m = a
        m.version = max(a.version, b.version)
        m.createdAt = min(a.createdAt, b.createdAt)
        m.updatedAt = newer.updatedAt
        // (Two main profiles are settled after merging: `Profiles.demotedMains`.)
        m.isMain = a.isMain || b.isMain
        if b.identityAt > a.identityAt { m.name = b.name; m.picture = b.picture; m.kids = b.kids; m.unreadKids = b.unreadKids; m.identityAt = b.identityAt }
        if m.isMain { m.kids = nil; m.unreadKids = nil }
        // The PIN belongs to the main profile; a readable one wins over one this build can't read.
        if m.isMain {
            m.kidsPin = KidsPin.newest(a.kidsPin, b.kidsPin)
            m.unreadKidsPin = m.kidsPin == nil ? (a.unreadKidsPin ?? b.unreadKidsPin) : nil
        } else {
            m.kidsPin = nil; m.unreadKidsPin = nil
        }
        if b.settingsAt > a.settingsAt { m.settings = b.settings; m.settingsAt = b.settingsAt }
        if b.imdbLinkAt > a.imdbLinkAt { m.imdbLink = b.imdbLink; m.imdbLinkAt = b.imdbLinkAt }
        m.watch.positions = mergedPositions(a.watch.positions, b.watch.positions)
        m.watch.hiddenCards = a.watch.hiddenCards.merging(b.watch.hiddenCards) { kept, _ in kept }
        m.watch.log = WatchLog.merged(a.watch.log, b.watch.log)
        m.watch.titles = TitleMarks.merged(a.watch.titles, b.watch.titles, now: now)
        m.ratings = TitleRatings.merged(a.ratings, b.ratings)
        m.myList = MyListLog.merged(a.myList, b.myList, now: now)
        m.followed = MyListLog.merged(a.followed, b.followed, now: now)
        m.recentSearches = newer.recentSearches
        m.subtitleChoices = newer.subtitleChoices.merging(older.subtitleChoices) { kept, _ in kept }
        m.extra = newer.extra ?? older.extra
        m.unreadSeen = ProfileFile.union(newer.unreadSeen, older.unreadSeen)
        m.unreadRatings = ProfileFile.union(newer.unreadRatings, older.unreadRatings)
        return m
    }

    /// Per file the newer position, watched at the later date of the two. Positions in a profile file are another
    /// device's as far as this one knows; this device's own unsent ones are flagged in `LibraryIndex`, not here.
    private static func mergedPositions(_ a: [Int64: WatchProgress], _ b: [Int64: WatchProgress]) -> [Int64: WatchProgress] {
        a.merging(b) { x, y in
            var kept = y.at > x.at ? y : x
            kept.watchedAt = WatchProgress.latest(x.watchedAt, y.watchedAt)
            return kept
        }.mapValues { position in
            var position = position
            position.pending = false
            position.source = .otherDevice
            return position
        }
    }
}
