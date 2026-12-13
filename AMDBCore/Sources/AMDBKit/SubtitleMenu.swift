import AMDBCore
import Foundation

/// The preferred subtitle languages, in order (ISO 639-1; empty = subtitles off). Files and settings also keep the
/// first one as `subtitleLanguage`, which older builds read and write.
public enum SubtitleLanguages {
    /// The list as read. Without a list (an older file): `[first]`. With one whose first entry isn't `first`: an older
    /// build changed the one language it knows, so that change wins (moved to the front; nil turns subtitles off).
    public static func read(list: [String]?, first: String?) -> [String] {
        guard let list else { return first.map { [$0] } ?? [] }
        let cleaned = clean(list)
        guard cleaned.first != first else { return cleaned }
        guard let first else { return [] }
        return [first] + cleaned.filter { $0 != first }
    }

    /// Trimmed, without empty entries, each language once (its first place kept).
    public static func clean(_ list: [String]) -> [String] {
        var seen: Set<String> = []
        return list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The language at `index` moved `offset` places (Apple TV's Move Up / Move Down); unchanged past either end.
    public static func moving(_ list: [String], from index: Int, by offset: Int) -> [String] {
        let target = index + offset
        guard list.indices.contains(index), list.indices.contains(target) else { return list }
        var list = list
        list.swapAt(index, target)
        return list
    }
}

/// One row of the subtitles list: where it comes from, its language and what the row says.
public struct SubtitleOption: Sendable, Hashable, Identifiable {
    public enum Source: Sendable, Hashable {
        /// put.io's or the server's track (`SubtitleFinder.putioTracks`).
        case track(key: String)
        case openSubtitles(fileID: Int)
        /// Inside the file, read by the built-in player.
        case embedded(id: Int)
        /// Captions carried by the video stream (Apple's player on Apple TV).
        case stream(id: String)
    }

    public let source: Source
    /// ISO 639-1; nil when the track doesn't say.
    public let language: String?
    public let title: String
    /// "put.io" (or the server's name), "In the File", "OpenSubtitles", "In the Video".
    public let origin: String
    /// OpenSubtitles: made for this exact file.
    public let matchesFile: Bool

    public init(source: Source, language: String?, title: String, origin: String, matchesFile: Bool = false) {
        self.source = source; self.language = language; self.title = title; self.origin = origin; self.matchesFile = matchesFile
    }

    public var id: String {
        switch source {
        case let .track(key): "track-\(key)"
        case let .openSubtitles(fileID): "os-\(fileID)"
        case let .embedded(id): "embedded-\(id)"
        case let .stream(id): "stream-\(id)"
        }
    }

    /// What the row says under its title.
    public var sourceLine: String { matchesFile ? "\(origin) · \(SubtitleMenu.matchesThisFile)" : origin }
}

/// One language's rows (nil language: "Other").
public struct SubtitleGroup: Sendable, Equatable, Identifiable {
    public let language: String?
    public let name: String
    public let options: [SubtitleOption]
    public var id: String { language ?? "other" }
}

/// The subtitles list on every platform: Off, then one section per language (preferred ones first, in order; the
/// rest by name; tracks with no language last, under "Other").
public enum SubtitleMenu {
    public static let inTheFile = "In the File"
    public static let inTheVideo = "In the Video"
    public static let openSubtitles = "OpenSubtitles"
    public static let other = "Other"
    public static let searchOpenSubtitles = "Search OpenSubtitles"
    public static let matchesThisFile = "matches this file"

    /// ISO 639-1 for a tag ("eng", "pt-pt") or an English name ("English"); nil when unknown.
    public static func language(_ codeOrName: String?) -> String? {
        guard let codeOrName, !codeOrName.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let code = LanguageMatcher.code(codeOrName)
        return code.isEmpty ? nil : LanguageMatcher.normalize(code)
    }

    public static func option(track: PutioSubtitle, sourceName: String) -> SubtitleOption {
        SubtitleOption(source: .track(key: track.key),
                       language: language(track.languageCode) ?? language(track.language),
                       title: track.name ?? track.language ?? "Subtitle",
                       origin: track.source == "mkv" ? inTheFile : track.source == OfflineSubtitlePlan.savedSource ? openSubtitles : sourceName)
    }

    public static func option(result: SubtitleResult) -> SubtitleOption {
        SubtitleOption(source: .openSubtitles(fileID: result.fileID), language: language(result.language),
                       title: result.release, origin: openSubtitles, matchesFile: result.hashMatch)
    }

    /// "French" in the device's language; the code itself when unknown.
    public static func displayName(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code)?.capitalized(with: Locale.current) ?? code.uppercased()
    }

    public static func groups(_ options: [SubtitleOption], preferred: [String],
                              name: (String) -> String = displayName) -> [SubtitleGroup] {
        var byLanguage: [String: [SubtitleOption]] = [:]
        var unknown: [SubtitleOption] = []
        for option in options {
            if let language = option.language { byLanguage[language, default: []].append(option) } else { unknown.append(option) }
        }
        var seen: Set<String> = []
        let first = preferred.map(LanguageMatcher.normalize).filter { byLanguage[$0] != nil && seen.insert($0).inserted }
        let rest = byLanguage.keys.filter { !seen.contains($0) }
            .sorted { a, b in
                let order = name(a).localizedCaseInsensitiveCompare(name(b))
                return order == .orderedSame ? a < b : order == .orderedAscending
            }
        var groups = (first + rest).map { SubtitleGroup(language: $0, name: name($0), options: byLanguage[$0] ?? []) }
        if !unknown.isEmpty { groups.append(SubtitleGroup(language: nil, name: other, options: unknown)) }
        return groups
    }
}

/// Moving subtitles earlier or later.
public enum SubtitleTiming {
    public static let steps: [Double] = [-5, -1, -0.5, 0.5, 1, 5]

    /// "In sync", or the offset with its sign: "−10.0 s", "+0.5 s".
    public static func label(_ offset: Double) -> String {
        let tenths = (offset * 10).rounded() / 10
        guard tenths != 0 else { return "In sync" }
        return "\(tenths < 0 ? "−" : "+")\(String(format: "%.1f", abs(tenths))) s"
    }

    /// "−5 s", "+0.5 s".
    /// What VoiceOver says for a step: "Show subtitles 1 second earlier", "… 0.5 seconds later".
    public static func spokenStep(_ step: Double) -> String {
        let amount = abs(step)
        let unit = amount == 1 ? "second" : "seconds"
        return "Show subtitles \(String(format: "%g", amount)) \(unit) \(step < 0 ? "earlier" : "later")"
    }

    public static func stepTitle(_ step: Double) -> String {
        "\(step < 0 ? "−" : "+")\(String(format: "%g", abs(step))) s"
    }
}
