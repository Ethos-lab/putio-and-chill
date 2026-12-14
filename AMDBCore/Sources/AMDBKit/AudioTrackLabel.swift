import Foundation

/// What a player knows about one audio track, for the Audio menu.
public struct AudioTrackInfo: Sendable, Equatable {
    /// An ISO 639 code or language tag ("eng", "en", "pt-BR"); nil, empty or "und" when unknown.
    public var language: String?
    /// The track's own name (put.io's NAME, the file's title), when it has one.
    public var name: String?
    public var channels: Int?
    /// The format in plain words ("DTS", "Dolby Digital"; see `AudioTrackLabel.codecName`), told only when two rows
    /// would otherwise read the same.
    public var codec: String?

    public init(language: String?, name: String? = nil, channels: Int? = nil, codec: String? = nil) {
        self.language = language
        self.name = name
        self.channels = channels
        self.codec = codec
    }
}

/// The Audio menu's rows: language, name, channels ("English · Stereo", "Spanish · Commentary · 5.1").
public enum AudioTrackLabel {
    /// One label per track, in order. Rows that would read the same add their format, then their number.
    public static func labels(_ tracks: [AudioTrackInfo], locale: Locale = .current) -> [String] {
        let base = tracks.enumerated().map { label($0.element, number: $0.offset + 1, locale: locale) }
        let withFormat = base.enumerated().map { index, text in
            let same = base.indices.filter { base[$0] == text }
            // The format, when it tells them apart.
            guard same.count > 1, Set(same.map { tracks[$0].codec ?? "" }).count > 1,
                  let codec = tracks[index].codec, !codec.isEmpty else { return text }
            return "\(text) · \(codec)"
        }
        return withFormat.enumerated().map { index, text in
            withFormat.filter { $0 == text }.count > 1 ? "\(text) · \(index + 1)" : text
        }
    }

    /// "Mono", "Stereo", "5.1", "7.1", else "4 channels"; nil when unknown.
    public static func channelsText(_ channels: Int?) -> String? {
        guard let channels, channels > 0 else { return nil }
        return switch channels {
        case 1: "Mono"
        case 2: "Stereo"
        case 6: "5.1"
        case 8: "7.1"
        default: "\(channels) channels"
        }
    }

    /// An audio format in plain words, from an ffmpeg codec name (built-in player) or a FourCC (Apple's player).
    public static func codecName(_ codec: String) -> String? {
        let key = codec.trimmingCharacters(in: .whitespaces).lowercased()
        guard !key.isEmpty else { return nil }
        let names = ["dts": "DTS", "dtsc": "DTS", "dtsh": "DTS", "dtsl": "DTS", "truehd": "TrueHD", "mlpa": "TrueHD",
                     "ac3": "Dolby Digital", "ac-3": "Dolby Digital", "eac3": "Dolby Digital+", "ec-3": "Dolby Digital+",
                     "aac": "AAC", "mp4a": "AAC", "mp3": "MP3", ".mp3": "MP3", "flac": "FLAC", "fla": "FLAC",
                     "opus": "Opus", "vorbis": "Vorbis", "alac": "ALAC"]
        return names[key] ?? key.uppercased()
    }

    private static func label(_ track: AudioTrackInfo, number: Int, locale: Locale) -> String {
        let language = languageName(track.language, locale: locale)
        var channels = channelsText(track.channels)
        var name = usefulName(track.name, language: language, code: track.language, channels: channels)
        // A layout in the name ("English (5.1)", "Commentary (5.1)") reads as the channels, which a stream may not tell.
        if let found = name.map(splitLayout) {
            name = found.name
            if channels == nil { channels = found.layout }
        }
        if let current = name, let channels, current.caseInsensitiveCompare(channels) == .orderedSame { name = nil }
        let first = language ?? name ?? "Track \(number)"
        let rest = language == nil ? [channels] : [name, channels]
        return ([first] + rest.compactMap { $0 }).joined(separator: " · ")
    }

    private static func languageName(_ tag: String?, locale: Locale) -> String? {
        guard let tag = tag?.trimmingCharacters(in: .whitespaces), !tag.isEmpty,
              !["und", "zxx", "mis"].contains(tag.lowercased()) else { return nil }
        if tag.contains("-") || tag.contains("_") {
            // "pt-BR": the language with its region.
            let parts = tag.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
            let code = LanguageMatcher.normalize(parts[0])
            if let base = locale.localizedString(forLanguageCode: code) {
                if let region = parts.dropFirst().first(where: { $0.count == 2 }), let place = locale.localizedString(forRegionCode: region) {
                    return "\(base) (\(place))"
                }
                return base
            }
        }
        return locale.localizedString(forLanguageCode: LanguageMatcher.normalize(tag))
    }

    /// The name, unless it only repeats the language, its code or the channels; a name starting with the language
    /// keeps the rest ("Spanish Commentary" → "Commentary").
    private static func usefulName(_ name: String?, language: String?, code: String?, channels: String?) -> String? {
        guard var name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        // Made up by the built-in player for an untitled track: "ENG (dca)", "Track 2 (ac3)".
        if name.hasSuffix(")"), let open = name.lastIndex(of: "(") {
            let head = name[..<open].trimmingCharacters(in: .whitespaces)
            if head.range(of: #"^Track \d+$"#, options: .regularExpression) != nil { return nil }
            if let code, !code.isEmpty, head.caseInsensitiveCompare(code) == .orderedSame { return nil }
        }
        if let language {
            if name.caseInsensitiveCompare(language) == .orderedSame { return nil }
            if name.lowercased().hasPrefix(language.lowercased() + " ") {
                name = String(name.dropFirst(language.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        // What's left in brackets: "(5.1)", "(Commentary)".
        if name.hasPrefix("("), name.hasSuffix(")"), name.count > 2 {
            name = String(name.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        let lower = name.lowercased()
        if let code, !code.isEmpty, lower == code.lowercased() || LanguageMatcher.normalize(lower) == LanguageMatcher.normalize(code) {
            return nil
        }
        if let channels, lower == channels.lowercased() { return nil }
        return name.isEmpty ? nil : name
    }

    /// A channel layout as the menu says it ("5.1", "Stereo"), when the text is one: "2.0", "stereo", "5.1", "6ch".
    private static func layout(_ text: String) -> String? {
        let lower = text.trimmingCharacters(in: .whitespaces).lowercased()
        switch lower {
        case "mono", "1.0": return "Mono"
        case "stereo", "2.0": return "Stereo"
        default: break
        }
        if lower.range(of: #"^\d\.\d$"#, options: .regularExpression) != nil { return lower }
        if let match = lower.firstMatch(of: /^(\d+) ?ch(annels)?$/), let count = Int(match.1) { return channelsText(count) }
        return nil
    }

    /// A name that is a layout, or ends with one in brackets or after a space: the rest of the name and the layout.
    private static func splitLayout(_ name: String) -> (name: String?, layout: String?) {
        if let whole = layout(name) { return (nil, whole) }
        if name.hasSuffix(")"), let open = name.lastIndex(of: "("),
           let found = layout(String(name[name.index(after: open)..<name.index(before: name.endIndex)])) {
            let rest = name[..<open].trimmingCharacters(in: .whitespaces)
            return (rest.isEmpty ? nil : rest, found)
        }
        if let space = name.lastIndex(of: " "), let found = layout(String(name[name.index(after: space)...])) {
            let rest = name[..<space].trimmingCharacters(in: .whitespaces)
            return (rest.isEmpty ? nil : rest, found)
        }
        return (name, nil)
    }
}
