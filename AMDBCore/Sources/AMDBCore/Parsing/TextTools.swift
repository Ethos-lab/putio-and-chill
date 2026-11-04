import Foundation

/// Text helpers for reading web pages and sizes: regex captures, tags removed, entities decoded, "3.1 GB" in bytes.
public enum TextTools {
    /// "3.1 GB" → bytes. Torrent sites count in 1024s.
    public static func bytes(_ number: String, unit: String) -> Int64? {
        guard let value = Double(number.replacingOccurrences(of: ",", with: "")) else { return nil }
        let power: Double = switch unit.uppercased().first {
        case "K": 1
        case "M": 2
        case "G": 3
        case "T": 4
        default: 0
        }
        return Int64(value * pow(1024, power))
    }

    /// A size written out ("3.1 GB", "584 bytes"), or nil when the text isn't one.
    public static func size(_ text: String) -> Int64? {
        guard let parts = captures(#"^\s*([\d.,]+)\s*([KMGT]i?B|bytes?|B)\s*$"#, in: text).first else { return nil }
        return bytes(parts[1], unit: parts[2])
    }

    /// The words to search with. Apostrophes dropped ("Grey's" → "Greys") and other punctuation turned into spaces.
    public static func keywords(_ text: String) -> String {
        text.replacingOccurrences(of: #"['’]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }


    /// Every match's groups (index 0 is the whole match); `.` crosses lines.
    public static func captures(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            (0..<match.numberOfRanges).map { index in
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : ns.substring(with: range)
            }
        }
    }

    /// Tags removed, entities decoded, whitespace collapsed.
    public static func plainText(_ html: String) -> String {
        decodeEntities(html.replacingOccurrences(of: #"<[^>]*>"#, with: " ", options: .regularExpression))
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    public static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = text
        for (entity, char) in [("&quot;", "\""), ("&#39;", "'"), ("&#039;", "'"), ("&apos;", "'"), ("&lt;", "<"),
                               ("&gt;", ">"), ("&nbsp;", " ")] {
            out = out.replacingOccurrences(of: entity, with: char)
        }
        for match in captures(#"&#(x?)([0-9A-Fa-f]+);"#, in: out) {
            let value = UInt32(match[2], radix: match[1].isEmpty ? 10 : 16).flatMap(Unicode.Scalar.init)
            if let value { out = out.replacingOccurrences(of: match[0], with: String(Character(value))) }
        }
        return out.replacingOccurrences(of: "&amp;", with: "&")
    }
}
