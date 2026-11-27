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
