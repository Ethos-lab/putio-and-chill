import Foundation

/// Subtitle files next to a video (WebDAV servers, Files-app folders): `.srt` or `.vtt` with the video's own name,
/// optionally tagged with a language and `forced` / `foreign` (forced) / `sdh` / `cc` / `hi` (SDH, only after a
/// language: `en.hi` is English for the hard of hearing, a lone `hi` is Hindi) / `default` before the extension: "Sintel (2010).srt",
/// "Sintel (2010).en.srt", "Sintel (2010).eng.forced.srt", "Sintel (2010).English.SDH.vtt".
public enum SidecarSubtitles {
    public static let extensions: Set<String> = ["srt", "vtt"]

    /// What a subtitle file's name says about it.
    public struct Tags: Sendable, Hashable {
        /// An ISO 639 code as written ("en", "eng", "pt-BR") or, for a language's name, its 2-letter code ("English" →
        /// "en"); nil when the name has none.
        public let language: String?
        public let isForced: Bool
        /// For the deaf and hard of hearing (sound descriptions).
        public let isSDH: Bool
    }

    /// Tags that say nothing about the language: ISO 639's "undetermined", "no linguistic content", "multiple" and
    /// "extended", as media tools write them. A file tagged so has no language.
    static let notLanguages: Set<String> = ["und", "zxx", "mul", "ext"]

    /// A subtitle file by its extension (any case); hidden files aren't.
    public static func isSubtitle(_ name: String) -> Bool {
        !name.hasPrefix(".") && extensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// The tags when `subtitle` belongs to `video` (both file names, in the same folder): the video's name without its
    /// extension (any case), then only tags this understands; nil otherwise ("Sintel (2010) Part 2.srt" isn't
    /// "Sintel (2010).mkv"'s, nor is "Sintel (2010).Director's Cut.srt").
    public static func tags(of subtitle: String, for video: String) -> Tags? {
        guard isSubtitle(subtitle) else { return nil }
        let base = (video as NSString).deletingPathExtension
        let stem = (subtitle as NSString).deletingPathExtension
        guard !base.isEmpty, stem.count >= base.count,
              stem.prefix(base.count).compare(base, options: .caseInsensitive) == .orderedSame else { return nil }
        let rest = stem.dropFirst(base.count)
        if rest.isEmpty { return Tags(language: nil, isForced: false, isSDH: false) }
        guard rest.hasPrefix(".") else { return nil }
        var language: String?
        var forced = false, sdh = false
        for tag in rest.dropFirst().split(separator: ".", omittingEmptySubsequences: false).map(String.init) {
            switch tag.lowercased() {
            case "forced", "foreign": forced = true
            case "sdh", "cc": sdh = true
            case "default": break
            case "hi" where language != nil:
                // "hi" after a language is the "hearing impaired" flag (`Movie.en.hi.srt`); on its own (or first) it's
                // Hindi's code (`Movie.hi.srt`).
                sdh = true
            case let other where notLanguages.contains(other): break
            default:
                guard language == nil, let code = languageCode(tag) else { return nil }
                language = code
            }
        }
        return Tags(language: language, isForced: forced, isSDH: sdh)
    }

    /// The names among `names` (a folder's files) that are `video`'s subtitles, in their order.
    public static func matching(_ video: String, among names: [String]) -> [String] {
        names.filter { tags(of: $0, for: video) != nil }
    }

    /// A language tag: a 2- or 3-letter ISO 639 code (with a region, "pt-BR"), or a language's English name
    /// ("English", "persian"); nil for anything else.
    static func languageCode(_ tag: String) -> String? {
        let parts = tag.split(whereSeparator: { $0 == "-" || $0 == "_" })
        if let first = parts.first, (2...3).contains(first.count), first.allSatisfy(\.isASCIILetter), parts.count <= 2 {
            let code = Locale.LanguageCode(String(first).lowercased())
            if code.isISOLanguage { return tag }
            // Bibliographic 3-letter codes ("per", "ger", "fre") aren't ISO identifiers to Locale.
            if first.count == 3, LanguageMatcher.normalize(String(first)) != String(first).lowercased() { return tag }
        }
        guard tag.count > 3, tag.allSatisfy({ $0.isLetter }) else { return nil }
        return languageNames[tag.lowercased()]
    }

    /// English language names → 2-letter codes ("english" → "en"), plus "farsi".
    private static let languageNames: [String: String] = {
        let english = Locale(identifier: "en_US")
        var names: [String: String] = ["farsi": "fa"]
        for code in Locale.LanguageCode.isoLanguageCodes where code.identifier.count == 2 {
            if let name = english.localizedString(forLanguageCode: code.identifier)?.lowercased(), name.allSatisfy(\.isLetter) {
                names[name] = names[name] ?? code.identifier
            }
        }
        return names
    }()
}

private extension Character {
    var isASCIILetter: Bool { isASCII && isLetter }
}
