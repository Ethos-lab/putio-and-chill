import AMDBCore
import Foundation

/// What a download should come with, kept on its record when it starts: the languages of the profile that started it
/// (else the device's), when its missing ones were last tried, and what OpenSubtitles needs to find the file.
public struct OfflineSubtitleState: Codable, Sendable, Hashable {
    public var languages: [String]
    /// The last time the missing languages were looked for (at most once a day per download).
    public var triedAt: Date?
    public var fileName: String?
    public var fileSize: Int64?

    public init(languages: [String], triedAt: Date? = nil, fileName: String? = nil, fileSize: Int64? = nil) {
        self.languages = languages; self.triedAt = triedAt; self.fileName = fileName; self.fileSize = fileSize
    }

    /// The profile's subtitle languages; when none are known, the device's language.
    public static func languages(profile: [String], device: String? = Locale.current.language.languageCode?.identifier) -> [String] {
        let cleaned = SubtitleLanguages.clean(profile)
        if !cleaned.isEmpty { return cleaned }
        return device.map { [$0] } ?? []
    }
}

/// Which subtitles a finished download still needs, and when asking again is allowed.
@MainActor
public enum OfflineSubtitlePlan {
    /// `PutioSubtitle.source` of a subtitle fetched from OpenSubtitles for a download.
    public nonisolated static let savedSource = "saved-opensubtitles"

    public struct Languages: Sendable, Equatable {
        /// put.io's track for each language it has (put.io first).
        public let fromPutio: [PutioSubtitle]
        /// Languages put.io has nothing for: the best OpenSubtitles match, in the profile's order.
        public let fromOpenSubtitles: [String]
    }

    /// For each of the profile's languages not saved yet: put.io's track when it has one, else OpenSubtitles.
    public static func languages(profile languages: [String], saved: [String], putioTracks: [PutioSubtitle]) -> Languages {
        let have = Set(saved.map(LanguageMatcher.normalize))
        var seen: Set<String> = []
        var fromPutio: [PutioSubtitle] = []
        var fromOpenSubtitles: [String] = []
        for language in languages {
            let code = LanguageMatcher.normalize(language)
            guard !code.isEmpty, !have.contains(code), seen.insert(code).inserted else { continue }
            if let track = SubtitleFinder.bestTrack(putioTracks, for: code) { fromPutio.append(track) } else { fromOpenSubtitles.append(code) }
        }
        return Languages(fromPutio: fromPutio, fromOpenSubtitles: fromOpenSubtitles)
    }

    /// Missing languages are tried again at most once a day per download (the calendar day, in `calendar`'s zone).
    public static func mayRetry(triedAt: Date?, now: Date, calendar: Calendar = .current) -> Bool {
        guard let triedAt else { return true }
        return !calendar.isDate(triedAt, inSameDayAs: now)
    }

    /// OpenSubtitles counts its daily downloads per UTC day: on the day it said they were used up, it isn't asked.
    public static func mayAskOpenSubtitles(quotaReachedAt: Date?, now: Date) -> Bool {
        guard let quotaReachedAt else { return true }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        return !utc.isDate(quotaReachedAt, inSameDayAs: now)
    }

    /// The best of OpenSubtitles' results for one language: made for this exact file, then trusted uploads, then not
    /// machine-translated, then without hearing-impaired notes, then the most downloaded.
    public static func best(_ results: [SubtitleResult]) -> SubtitleResult? {
        results.max { rank($0) < rank($1) }
    }

    private static func rank(_ r: SubtitleResult) -> (Int, Int, Int, Int, Int) {
        (r.hashMatch ? 1 : 0, r.trusted ? 1 : 0, r.machineTranslated ? 0 : 1, r.hearingImpaired ? 0 : 1, r.downloads)
    }
}
