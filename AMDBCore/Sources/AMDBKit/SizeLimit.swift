import Foundation

/// The Smart Get size limit as a bar: every whole GB up to `most`, then no limit at the end. The marks are spread
/// evenly, so small sizes get more of the bar than big ones, and pull the handle in when it's close.
public enum SizeLimit {
    /// Where the bar locks on.
    public static let marks: [Double] = [5, 10, 20, 40, 80]
    static let least: Double = 1
    static let most: Double = 80
    /// How near a mark (as a part of the whole bar) locks on to it.
    static let pull = 0.012

    /// Sizes at evenly spaced positions, from the start of the bar; the end is no limit.
    private static let anchors = [least] + marks
    private static var segments: Double { Double(anchors.count) }

    /// Where a limit is on the bar, from 0 to 1 (nil, no limit: 1).
    public static func position(of limit: Double?) -> Double {
        guard let limit else { return 1 }
        let size = min(max(limit, least), most)
        let index = min(anchors.lastIndex { $0 <= size } ?? 0, anchors.count - 2)
        return (Double(index) + (size - anchors[index]) / (anchors[index + 1] - anchors[index])) / segments
    }

    /// The limit at a place on the bar: a mark when it's close to one, else the nearest whole GB.
    public static func limit(at position: Double) -> Double? {
        let position = min(max(position, 0), 1)
        if let mark = marks.first(where: { abs(self.position(of: $0) - position) <= pull }) { return mark }
        let place = position * segments
        let index = Int(place)
        // Between the last mark and the end: whichever is nearer.
        guard index < anchors.count - 1 else { return place - Double(anchors.count - 1) < 0.5 ? most : nil }
        return (anchors[index] + (place - Double(index)) * (anchors[index + 1] - anchors[index])).rounded()
    }

    /// One GB more; past the most, no limit.
    public static func more(than limit: Double?) -> Double? {
        guard let limit else { return nil }
        let next = limit.rounded(.down) + 1
        return next > most ? nil : max(next, least)
    }

    /// One GB less; from no limit, the most.
    public static func less(than limit: Double?) -> Double? {
        guard let limit else { return most }
        return min(max(limit.rounded(.up) - 1, least), most)
    }

    /// "10 GB", "No limit".
    public static func text(_ limit: Double?) -> String {
        limit.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) GB" } ?? "No limit"
    }
}

/// "Versions list shows": the lowest resolution listed.
public enum LowestResolution {
    public static let choices: [(label: String, value: Int?)] = [
        ("All", nil), ("720p and higher", 720), ("1080p and higher", 1080), ("4K and higher", 2160), ("8K only", 4320),
    ]
}
