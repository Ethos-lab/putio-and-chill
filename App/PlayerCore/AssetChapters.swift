import AMDBKit
import AVFoundation

/// A file's chapters as Apple's player reads them (an MP4's or MOV's chapter track), for credits detection. Both
/// players use it: the iPhone's `AVPlayerBackend` and the Apple TV's player.
@MainActor
enum AssetChapters {
    /// HLS streams (put.io's, a server's transcode) have no chapters, so they aren't asked.
    static func canHave(url: URL) -> Bool { url.pathExtension.lowercased() != "m3u8" }

    /// The asset's chapters (untitled ones as "Chapter N"); none when they can't be read.
    static func load(from asset: AVAsset) async -> [ChapterMark] {
        let groups = (try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: Locale.preferredLanguages)) ?? []
        var chapters: [ChapterMark] = []
        for (index, group) in groups.enumerated() {
            let range = group.timeRange
            guard range.start.seconds.isFinite, range.duration.seconds.isFinite else { continue }
            let titleItem = AVMetadataItem.metadataItems(from: group.items, filteredByIdentifier: .commonIdentifierTitle).first
                ?? group.items.first { $0.commonKey == .commonKeyTitle }
            let title = (try? await titleItem?.load(.stringValue)) ?? nil
            chapters.append(ChapterMark(name: title ?? "Chapter \(index + 1)", start: range.start.seconds,
                                        duration: range.duration.seconds))
        }
        return chapters
    }
}
