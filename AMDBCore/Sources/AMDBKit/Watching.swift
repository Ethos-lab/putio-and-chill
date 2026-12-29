import AMDBCore
import Foundation

/// Chooses the release Smart Get sends.
public enum SmartPicker {
    /// Preferred resolution first, then the nearest lower one, then higher; within a resolution, most seeders.
    /// Dead (0 seeders) and oversized releases are never picked; unknown sizes are allowed. Disc images aren't
    /// either: put.io can't stream them. A cinema recording or other poor copy (`Release.issues`) is taken only when
    /// there's nothing better in any resolution, a recording last of all.
    public static func pick(_ releases: [Release], rule: SmartGetRule) -> Release? {
        let live = releases.filter { leftOut($0, rule: rule) == nil }
        guard !live.isEmpty else { return nil }
        let preferred = rule.resolution ?? Resolution.uhd2160.rawValue
        func priority(_ release: Release) -> Int {
            let value = release.parsed.resolution.rawValue
            if value == preferred { return 0 }
            if release.parsed.resolution == .unknown { return 10_000 }
            return value < preferred ? 10 + (preferred - value) : 5_000 + (value - preferred)
        }
        func poorness(_ release: Release) -> Int {
            let issues = release.issues
            return issues.contains(.camera) ? 2 : issues.isEmpty ? 0 : 1
        }
        let ranked = live.map { ($0, (poorness($0), priority($0), -($0.seeders ?? 0))) }
        return ranked.min { $0.1 < $1.1 }?.0
    }

    /// Why `pick` leaves releases out, counted (for saying why nothing was sent).
    public struct Leftovers: Sendable, Equatable {
        public var dead = 0
        public var tooBig = 0
        /// Disc images: put.io can't stream them.
        public var notStreamable = 0
        public var fakes = 0
        public init(dead: Int = 0, tooBig: Int = 0, notStreamable: Int = 0, fakes: Int = 0) {
            self.dead = dead; self.tooBig = tooBig; self.notStreamable = notStreamable; self.fakes = fakes
        }
    }

    public static func leftovers(_ releases: [Release], rule: SmartGetRule) -> Leftovers {
        var counts = Leftovers()
        for release in releases {
            switch leftOut(release, rule: rule) {
            case .notStreamable?: counts.notStreamable += 1
            case .dead?: counts.dead += 1
            case .tooBig?: counts.tooBig += 1
            case nil: break
            }
        }
        return counts
    }

    private enum LeftOut { case notStreamable, dead, tooBig }

    private static func leftOut(_ release: Release, rule: SmartGetRule) -> LeftOut? {
        if ReleaseSafety.isDiscImage(release.name) { return .notStreamable }
        if (release.seeders ?? 0) <= 0 { return .dead }
        if let cap = rule.maxSizeGB.map({ Int64($0 * 1_000_000_000) }), let size = release.sizeBytes, size > cap { return .tooBig }
        return nil
    }
}

extension SmartPicker {
    /// `pick`, then a look at the winner's files (`check`); a fake is set aside and the next best taken, up to
    /// `attempts` times. Most winners were already checked by the search, so this rarely waits. `rejected`: how many
    /// were set aside.
    public static func pickChecked(_ releases: [Release], rule: SmartGetRule, attempts: Int = 4,
                                   check: @Sendable (Release) async -> ReleaseRejection?) async -> (release: Release?, rejected: Int) {
        var pool = releases
        var rejected = 0
        for _ in 0..<max(attempts, 1) {
            guard let candidate = pick(pool, rule: rule) else { break }
            guard await check(candidate) != nil else { return (candidate, rejected) }
            pool.removeAll { $0.id == candidate.id }
            rejected += 1
        }
        return (nil, rejected)
    }
}

/// Why Smart Get sent nothing, in words every screen can show.
public struct NoMatchReason: Sendable, Equatable {
    /// "S02E05", "Season 2", the movie's title.
    public var subject: String
    /// Versions found, the hidden fakes included.
    public var found: Int
    public var leftovers: SmartPicker.Leftovers
    /// Sources that didn't answer.
    public var unanswered: [String]
    /// The Smart Get size limit, for "over your 10 GB limit".
    public var limitGB: Double?
    /// An episode: its season was searched too and had nothing usable.
    public var seasonChecked = false
    /// No search source is set up (no search-sources.json in put.io, or every source switched off).
    public var noSources = false

    public init(subject: String, found: Int, leftovers: SmartPicker.Leftovers = .init(), unanswered: [String] = [],
                limitGB: Double? = nil, seasonChecked: Bool = false) {
        self.subject = subject; self.found = found; self.leftovers = leftovers; self.unanswered = unanswered
        self.limitGB = limitGB; self.seasonChecked = seasonChecked
    }

    public static func subject(of query: MediaQuery) -> String {
        switch query {
        case let .episode(_, _, season, episode): String(format: "S%02dE%02d", season, episode)
        case let .season(_, _, season): "Season \(season)"
        case let .movie(_, title, _): title
        case let .text(text): "\u{201C}\(text)\u{201D}"
        }
    }

    public static let noSourcesMessage = "No search sources are set up. Add \(SourcesFile.fileName) to the top folder of your put.io, "
        + "or switch a source on in Settings → Sources."

    public var message: String {
        if noSources { return Self.noSourcesMessage }
        let silent = Self.list(unanswered)
        var text: String
        if found == 0, let silent {
            text = "Nothing found for \(subject), and \(silent) didn't answer. Check your connection or VPN, then try again."
        } else if found == 0 {
            text = "No source has \(subject)."
        } else {
            let why = [
                Self.count(leftovers.dead, "has no seeders", "have no seeders"),
                Self.count(leftovers.tooBig, "is over your \(limitText) limit", "are over your \(limitText) limit"),
                Self.count(leftovers.notStreamable, "is a disc image put.io can't stream", "are disc images put.io can't stream"),
                Self.count(leftovers.fakes, "looks fake", "look fake"),
            ].compactMap { $0 }
            let versions = found == 1 ? "1 version" : "\(found) versions"
            text = why.isEmpty ? "Found \(versions) of \(subject), but none can be used."
                : "Found \(versions) of \(subject), but none can be used: \(why.joined(separator: ", "))."
            if let silent { text += " \(silent) didn't answer." }
        }
        if seasonChecked { text += " No usable season pack either." }
        return text
    }

    private var limitText: String {
        guard let limitGB else { return "size" }
        return limitGB == limitGB.rounded() ? "\(Int(limitGB)) GB" : "\(limitGB) GB"
    }

    private static func count(_ n: Int, _ one: String, _ many: String) -> String? {
        n == 0 ? nil : n == 1 ? "1 \(one)" : "\(n) \(many)"
    }

    private static func list(_ names: [String]) -> String? {
        guard let last = names.last else { return nil }
        return names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last
    }
}

/// An episode that's missing or weak, and its season's pack, which is better: the app asks before sending the pack.
public struct SeasonOffer: Sendable, Equatable {
    public let pack: Release
    /// The weak episode version (nil when there's none to send).
    public let episode: Release?
    public let season: Int
    public let episodeNumber: Int

    public init(pack: Release, episode: Release?, season: Int, episodeNumber: Int) {
        self.pack = pack; self.episode = episode; self.season = season; self.episodeNumber = episodeNumber
    }

    public var title: String {
        guard let episode else {
            return "Episode \(episodeNumber) isn't available. Download all of Season \(season) instead?"
        }
        let seeders = episode.seeders ?? 0
        return "Episode \(episodeNumber) has only \(seeders) \(seeders == 1 ? "seeder" : "seeders") and may not finish. "
            + "Download all of Season \(season) instead?"
    }

    /// Where nothing can be asked (the player's next-up): "Episode 6 isn't available on its own. Season 2 is: get it
    /// from the show's page."
    public var elsewhereNote: String {
        "Episode \(episodeNumber) isn't available on its own. Season \(season) is: get it from the show's page."
    }

    /// "12.4 GB · 180 seeders".
    public var detail: String {
        [pack.sizeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) },
         pack.seeders.map { "\($0) seeders" }].compactMap { $0 }.joined(separator: " · ")
    }
}

/// When a season pack is offered for one episode.
public enum SeasonFallback {
    /// An episode version with fewer seeders may never finish.
    public static let weakSeeders = 5
    /// How many times the episode's seeders the pack needs to be worth the whole season.
    public static let packMultiple = 3

    public static func isWeak(_ episode: Release?) -> Bool {
        (episode?.seeders ?? 0) < weakSeeders
    }

    public static func prefersPack(_ pack: Release, over episode: Release?) -> Bool {
        guard let episode else { return true }
        return (pack.seeders ?? 0) >= packMultiple * max(episode.seeders ?? 0, 1)
    }

    /// The Smart Get rule for a whole season: the size limit is per episode.
    public static func packRule(_ rule: SmartGetRule, episodes: Int?) -> SmartGetRule {
        var pack = rule
        if let cap = rule.maxSizeGB, let episodes, episodes > 0 { pack.maxSizeGB = cap * Double(episodes) } else { pack.maxSizeGB = nil }
        return pack
    }
}

/// Matches stream language tags (2- or 3-letter, with or without region) to a preferred ISO 639-1 code.
public enum LanguageMatcher {
    private static let bibliographic = [
        "per": "fa", "ger": "de", "fre": "fr", "chi": "zh", "dut": "nl", "gre": "el", "cze": "cs", "rum": "ro",
        "slo": "sk", "arm": "hy", "geo": "ka", "ice": "is", "mac": "mk", "may": "ms", "bur": "my", "wel": "cy",
        "alb": "sq", "baq": "eu",
    ]

    public static func normalize(_ tag: String) -> String {
        let base = tag.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        if base.count == 3 {
            if let mapped = bibliographic[base] { return mapped }
            if let alpha2 = Locale.LanguageCode(base).identifier(.alpha2) { return alpha2 }
        }
        return base
    }

    /// An ISO 639 code for a playlist's LANGUAGE, from a tag ("eng", "pt-BR") or an English name ("English", which
    /// put.io sometimes gives instead of a code). Empty when unknown.
    public static func code(_ tagOrName: String) -> String {
        let trimmed = tagOrName.trimmingCharacters(in: .whitespaces)
        let tag = normalize(trimmed)
        if (2...3).contains(tag.count), tag.allSatisfy({ $0.isASCII && $0.isLetter }), Locale.LanguageCode(tag).isISOLanguage {
            return tag
        }
        guard !trimmed.isEmpty else { return "" }
        let english = Locale(identifier: "en")
        return Locale.LanguageCode.isoLanguageCodes.first {
            english.localizedString(forLanguageCode: $0.identifier)?.caseInsensitiveCompare(trimmed) == .orderedSame
        }.map { normalize($0.identifier) } ?? ""
    }

    public static func bestIndex(available: [String?], preferred: String) -> Int? {
        let wanted = normalize(preferred)
        return available.firstIndex { $0.map(normalize) == wanted }
    }
}

public enum SmartGetResult: Sendable, Equatable {
    case sent(Release)
    case noMatch(NoMatchReason)
    /// Nothing sent: the episode is missing or weak and its season's pack is better. The caller asks.
    case seasonOffer(SeasonOffer)
    case failed(AppError)
    /// Nothing sent: put.io already has it (downloading, or finished).
    case already(AlreadyAdded)
}
