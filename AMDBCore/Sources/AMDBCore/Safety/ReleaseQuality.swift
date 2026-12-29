import Foundation

/// What's poor about a version, read from its name and size, so nobody gets a cinema recording by mistake. Only clear
/// signs count: a version whose name says nothing isn't called poor.
public enum QualityIssue: Int, Sendable, Hashable, CaseIterable, Comparable {
    /// Filmed in a cinema (CAM, HDCAM, TS, TELESYNC).
    case camera
    /// An early or old copy (screener, telecine, VHS), or a file far too small for its resolution.
    case lowPicture
    /// Sound taken in a cinema or from a line feed (LiNE, MiC dubbed).
    case lowSound

    public static func < (a: QualityIssue, b: QualityIssue) -> Bool { a.rawValue < b.rawValue }
}

public enum ReleaseQuality {
    /// Words that mean a cinema recording wherever they stand.
    private static let camera = #"(?i)\b(?:HD|HQ|NEW|CLEAN)?[ .-]?(?:CAM[ .-]?RIP)\b|\b(?:HD|HQ)[ .-]?CAM\b|\bHD[ .-]?TS(?:RIP)?\b|\bTS[ .-]?RIP\b|\bTELE[ .-]?SYNC\b|\bP(?:RE)?[ .-]?DVD(?:[ .-]?RIP)?\b"#
    /// Short ones that can be part of a title ("Cam" (2018)), so they only count after it.
    private static let cameraTag = #"\b(?:CAM|Cam|TS|HDTS)\b"#
    private static let early = #"(?i)\b(?:DVD|BD|WEB|HD)[ .-]?SCR(?:EENER)?\b|\bTELECINE\b|\bHD[ .-]?TC\b|\bWORK[ .-]?PRINT\b|\bVHS[ .-]?RIP\b"#
    private static let earlyTag = #"\b(?:TC|R5|SCR|SCREENER|Screener|VHS)\b"#
    private static let sound = #"(?i)\b(?:CAM|TS|LINE|MIC)[ .-]?(?:AUDIO|DUB(?:BED)?)\b|\b(?:CLEAN(?:ED)?|BAD|LOW)[ .-]?(?:QUALITY[ .-]?)?AUDIO\b"#
    private static let soundTag = #"\b(?:LiNE|LINE|MiC|MD|LD)\b"#

    public static func isCamera(_ name: String) -> Bool { has(name, camera, tag: cameraTag) }

    /// `parsed.season`: an episode or season, whose size says little without its length.
    public static func issues(name: String, parsed: ParsedRelease, sizeBytes: Int64? = nil) -> [QualityIssue] {
        // One word for a recording: its sound is as poor as its picture.
        if isCamera(name) || parsed.source == "CAM" { return [.camera] }
        var issues: [QualityIssue] = []
        if has(name, early, tag: earlyTag) || isTooSmall(parsed, sizeBytes) { issues.append(.lowPicture) }
        if has(name, sound, tag: soundTag) { issues.append(.lowSound) }
        return issues
    }

    /// `tag` is looked for only after the title: past the year, episode or resolution.
    private static func has(_ raw: String, _ anywhere: String, tag: String) -> Bool {
        let name = raw.replacingOccurrences(of: "_", with: ".")
        if ReleaseSafety.matches(name, anywhere) { return true }
        // From the last year on: a title can hold one too ("2012" (2009)).
        let marks = [#"\b(?:19|20)\d{2}\b"#, #"(?i)\bS\d{1,2}(?:[ .]?E\d{1,3})?\b"#, #"(?i)\b(?:2160|1080|720|480)[pi]\b"#]
        let start = name.range(of: marks[0], options: [.regularExpression, .backwards]).flatMap { $0.lowerBound > name.startIndex ? $0.upperBound : nil }
            ?? marks.dropFirst().lazy.compactMap { name.range(of: $0, options: .regularExpression)?.upperBound }.first
        guard let start else { return false }
        // The last word after a dash is who made it, not what it is.
        let end = name.range(of: #"-[A-Za-z0-9]+(?:\[[^\]]*\])?\s*$"#, options: .regularExpression, range: start..<name.endIndex)?.lowerBound
        return ReleaseSafety.matches(String(name[start..<(end ?? name.endIndex)]), tag)
    }

    /// A film squeezed far below what its resolution needs. Well under the small copies people do like (a 1080p film
    /// is about 1.5 GB and up). Episodes and packs aren't judged: their length isn't known.
    private static func isTooSmall(_ parsed: ParsedRelease, _ sizeBytes: Int64?) -> Bool {
        guard let sizeBytes, sizeBytes > 0, parsed.season == nil, parsed.episode == nil else { return false }
        let megabytes: Int64 = switch parsed.resolution {
        case .uhd4320, .uhd2160: 2_500
        case .fhd1080: 800
        case .hd720: 450
        case .sd480, .unknown: 0
        }
        // The newer codecs need about a third less.
        let modern = parsed.codec == "H.265" || parsed.codec == "AV1"
        return sizeBytes < (modern ? megabytes * 2 / 3 : megabytes) * 1_000_000
    }
}

extension Release {
    public var issues: [QualityIssue] { ReleaseQuality.issues(name: name, parsed: parsed, sizeBytes: sizeBytes) }
}
