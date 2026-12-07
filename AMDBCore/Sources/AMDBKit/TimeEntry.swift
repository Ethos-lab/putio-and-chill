import Foundation

/// Go to Time: a time as the viewer types it, in seconds from the start (the player clamps it to the running time).
public enum TimeEntry {
    /// "1:05:30" (h:mm:ss), "65:30" (minutes:seconds), "45" (a lone number is minutes), or units in order ("1h5m",
    /// "1h 5m 30s", "5m", "90s"); spaces around it don't matter. Anything else is nil: empty, letters, a negative
    /// number, or 60 or more in the minutes or seconds of h:mm:ss (or the seconds of m:ss).
    public static func seconds(from text: String) -> Double? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return nil }
        if text.contains(":") { return clock(text) }
        if let minutes = number(text) { return Double(minutes * 60) }
        return units(text)
    }

    /// Digits only (no sign, no decimal point).
    private static func number<S: StringProtocol>(_ text: S) -> Int? {
        guard !text.isEmpty, text.count <= 9, text.allSatisfy(\.isASCIIDigit) else { return nil }
        return Int(text)
    }

    private static func clock(_ text: String) -> Double? {
        let fields = text.split(separator: ":", omittingEmptySubsequences: false).map { number($0) }
        guard fields.allSatisfy({ $0 != nil }) else { return nil }
        let values = fields.compactMap { $0 }
        switch values.count {
        case 2:
            guard values[1] < 60 else { return nil }
            return Double(values[0] * 60 + values[1])
        case 3:
            guard values[1] < 60, values[2] < 60 else { return nil }
            return Double(values[0] * 3600 + values[1] * 60 + values[2])
        default:
            return nil
        }
    }

    /// "1h 5m 30s": each unit at most once, hours before minutes before seconds, every number with its unit.
    private static func units(_ text: String) -> Double? {
        let order: [Character: (rank: Int, seconds: Int)] = ["h": (0, 3600), "m": (1, 60), "s": (2, 1)]
        var total = 0
        var lastRank = -1
        var digits = ""
        var sawUnit = false
        for character in text {
            if character.isASCIIDigit {
                digits.append(character)
            } else if let unit = order[character] {
                guard let value = number(digits), unit.rank > lastRank else { return nil }
                total += value * unit.seconds
                lastRank = unit.rank
                digits = ""
                sawUnit = true
            } else if character == " " {
                // Between a unit and the next number only ("1h 5m"), never inside a number ("1 2").
                guard digits.isEmpty else { return nil }
            } else {
                return nil
            }
        }
        guard digits.isEmpty, sawUnit else { return nil }
        return Double(total)
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
