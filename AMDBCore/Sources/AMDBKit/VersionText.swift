import AMDBCore
import Foundation

/// A version in plain words, read from its file name: "Web · Dolby Vision" over "H.265 · Atmos · FLUX". The name itself
/// is shown only on request.
public struct VersionText: Sendable, Equatable {
    /// The line read first: what kind of copy it is. The title comes first when it isn't the one asked for.
    public let headline: String
    /// Video format, sound and who made it. nil when the name says none of it.
    public let detail: String?
    /// What's poor about it, each with a short badge and a sentence.
    public let issues: [QualityIssue]

    /// `query`: what was searched for, so a different title, season or episode is named. `showsResolution`: the
    /// resolution leads (lists that aren't grouped by it).
    public init(_ release: Release, query: MediaQuery? = nil, showsResolution: Bool = false) {
        self.init(name: release.name, parsed: release.parsed, sizeBytes: release.sizeBytes, query: query, showsResolution: showsResolution)
    }

    public init(name: String, parsed: ParsedRelease? = nil, sizeBytes: Int64? = nil, query: MediaQuery? = nil, showsResolution: Bool = false) {
        let parsed = parsed ?? ReleaseNameParser.parse(name)
        issues = ReleaseQuality.issues(name: name, parsed: parsed, sizeBytes: sizeBytes)
        let resolution = showsResolution && parsed.resolution != .unknown ? parsed.resolution.shortLabel : nil
        let kind = [resolution, parsed.source.map(Self.source)].compactMap { $0 }
            + parsed.hdr.map { $0 == "DV" ? "Dolby Vision" : $0 }
            + [parsed.isExtended ? "Extended" : nil, Self.seasons(parsed)].compactMap { $0 }
        let format = [parsed.codec, parsed.audio.map(Self.audio), parsed.group ?? Self.bracketedGroup(name)].compactMap { $0 }
        let other = query.flatMap { Self.otherTitle(name, parsed, $0) }
        if let other {
            headline = other
            detail = Self.line(kind + format)
        } else if kind.isEmpty {
            // Nothing to say about it in words: its name is all there is.
            headline = name
            detail = Self.line(format)
        } else {
            headline = kind.joined(separator: " · ")
            detail = Self.line(format)
        }
    }

    private static func line(_ parts: [String]) -> String? { parts.isEmpty ? nil : parts.joined(separator: " · ") }

    private static func source(_ source: String) -> String {
        switch source {
        case "REMUX": "Blu-ray Remux"
        case "BluRay": "Blu-ray"
        case "WEB-DL", "WEB": "Web"
        case "WEBRip": "Web Rip"
        case "HDTV": "TV"
        case "DVDRip": "DVD"
        case "HDRip": "HD Rip"
        case "CAM": "Cinema Recording"
        default: source
        }
    }

    private static func audio(_ audio: String) -> String {
        switch audio {
        case "DD+": "Dolby Digital+"
        case "DD": "Dolby Digital"
        case "Atmos": "Dolby Atmos"
        default: audio
        }
    }

    private static func seasons(_ parsed: ParsedRelease) -> String? {
        guard let first = parsed.season, let last = parsed.seasonEnd else { return nil }
        return "Seasons \(first)–\(last)"
    }

    /// The maker at the end in brackets ("… [1080p] [WEB] [ABC]"), when it isn't a word about quality or sound.
    private static func bracketedGroup(_ name: String) -> String? {
        guard let match = name.firstMatch(of: /\[([A-Za-z][A-Za-z0-9.]{1,11})\]\s*$/) else { return nil }
        let word = String(match.1)
        let read = ReleaseNameParser.parse("Title 2000 \(word)")
        let isQuality = read.resolution != .unknown || read.source != nil || read.codec != nil || read.audio != nil || !read.hdr.isEmpty
        return isQuality ? nil : word
    }

    /// The title, year and episode in the name when they aren't what `query` asks for; always for a search by words.
    /// nil: it's the one asked for.
    private static func otherTitle(_ name: String, _ parsed: ParsedRelease, _ query: MediaQuery) -> String? {
        guard !parsed.title.isEmpty else { return name }
        let place: String? = switch (parsed.season, parsed.episode) {
        case let (season?, episode?): String(format: "S%02dE%02d", season, episode)
        case let (season?, nil) where parsed.seasonEnd == nil: "Season \(season)"
        default: nil
        }
        let full = ([parsed.year.map { "\(parsed.title) (\($0))" } ?? parsed.title] + [place].compactMap { $0 }).joined(separator: " · ")
        guard let title = query.title, folded(title) == folded(parsed.title) else { return full }
        let fits: Bool = switch query {
        case let .movie(_, _, year):
            parsed.season == nil && (year == nil || parsed.year == nil || abs(year! - parsed.year!) <= 1)
        case let .episode(_, _, season, episode):
            parsed.season == season && (parsed.episode.map { ($0...max($0, parsed.episodeEnd ?? $0)).contains(episode) } ?? true)
        case let .season(_, _, season):
            parsed.episode == nil && (parsed.season.map { ($0...max($0, parsed.seasonEnd ?? $0)).contains(season) } ?? true)
        case .text: false
        }
        return fits ? nil : full
    }

    private static func folded(_ title: String) -> String {
        MediaQuery.searchTitle(title).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

extension QualityIssue {
    public var badge: String {
        switch self {
        case .camera: "CAM"
        case .lowPicture: "Low Quality"
        case .lowSound: "Low Quality Sound"
        }
    }

    public var explanation: String {
        switch self {
        case .camera: "Filmed in a cinema: poor picture and sound."
        case .lowPicture: "An early copy or a very small file: the picture is likely poor."
        case .lowSound: "The sound was recorded in a cinema or over a line, so it's likely poor."
        }
    }
}

/// The versions in one resolution, or the poor ones of every resolution.
public struct VersionGroup: Sendable, Equatable, Identifiable {
    /// nil: cinema recordings and other poor copies, whatever resolution they claim.
    public let resolution: Resolution?
    public let releases: [Release]
    public var id: Resolution? { resolution }
    public var title: String {
        guard let resolution else { return "CAM & Low Quality" }
        return resolution == .unknown ? "Unknown Quality" : resolution.shortLabel
    }
    /// Its versions come in several resolutions, so each says its own.
    public var isMixed: Bool { resolution == nil }

    /// How many a list shows of one group before "Show 9 More".
    public static let shownAtFirst = 4

    /// `releases`, in their order, by resolution: the highest first, the unknown ones after them, the poor ones last.
    static func groups(_ releases: [Release]) -> [VersionGroup] {
        let split = Dictionary(grouping: releases) { $0.issues.isEmpty }
        let good = Dictionary(grouping: split[true] ?? [], by: \.parsed.resolution)
            .sorted { $0.key > $1.key }
            .map { VersionGroup(resolution: $0.key, releases: $0.value) }
        return good + (split[false].map { [VersionGroup(resolution: nil, releases: $0)] } ?? [])
    }

    /// The first few of a list that `isOpen` shows whole. One left over is shown rather than hidden behind a button.
    public static func shown(_ releases: [Release], isOpen: Bool) -> [Release] {
        isOpen || releases.count <= shownAtFirst + 1 ? releases : Array(releases.prefix(shownAtFirst))
    }
}
