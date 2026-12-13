import AMDBCore
import Foundation
import Observation

public enum AutoCleaner {
    /// Movies finished in AMDB at least `olderThanDays` ago (by any profile: `finished` is the device's). Shows,
    /// unmatched files and other sources' files (it deletes from put.io) are never candidates, nor a movie someone
    /// here is part-way through (`inProgress`, `AppModel.autoCleanInProgress`).
    public static func candidates(entries: [LibraryEntry], finished: [FinishedFile], olderThanDays: Int?, now: Date,
                                  inProgress: Set<Int64> = []) -> [LibraryEntry] {
        guard let days = olderThanDays else { return [] }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        let due = Set(finished.filter { $0.at <= cutoff }.map(\.fileID)).subtracting(inProgress)
        return entries.filter { $0.isPutio && due.contains($0.id) && $0.match?.mediaType == .movie }
    }
}

/// Where an offline copy lives, kept relative to the app's home: the container path changes with app updates,
/// and the download system reports locations under /private/var while the home directory says /var. The Mac app is
/// sandboxed, so its home is itself inside the user's Library (`~/Library/Containers/<id>/Data`).
public enum DownloadPaths {
    /// What to save for a finished download's location.
    public static func stored(location: String, home: String) -> String {
        let homeVariants = [home, "/private" + home, home.replacingOccurrences(of: "/private", with: "")]
        for prefix in homeVariants where location.hasPrefix(prefix + "/") {
            return String(location.dropFirst(prefix.count + 1))
        }
        return containerRelative(location) ?? location
    }

    /// The absolute path for a saved location in the current container (also fixes records saved by older builds:
    /// absolute paths from an old container, and the Mac's paths saved from the user's home).
    public static func resolve(stored: String, home: String) -> String {
        guard stored.hasPrefix("/") else {
            if stored.hasPrefix("Library/Containers/"), let relative = containerRelative("/" + stored) { return home + "/" + relative }
            return home + "/" + stored
        }
        if let relative = containerRelative(stored) { return home + "/" + relative }
        return stored
    }

    /// The part of a path inside an app container: after `…/Containers/Data/Application/<UUID>/` (iPhone, iPad) or
    /// `…/Library/Containers/<id>/Data/` (Mac).
    private static func containerRelative(_ path: String) -> String? {
        if let range = path.range(of: "/Containers/Data/Application/") {
            let rest = path[range.upperBound...]
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            return String(rest[rest.index(after: slash)...])
        }
        if let range = path.range(of: "/Library/Containers/") {
            let rest = path[range.upperBound...]
            guard let data = rest.range(of: "/Data/") else { return nil }
            return String(rest[data.upperBound...])
        }
        return nil
    }
}

/// Offline copies on this device.
@Observable @MainActor
public final class DownloadsIndex {
    public private(set) var records: [DownloadRecord] = []
    /// The order downloads run in (3 at a time), saved with the records so it survives the app closing.
    public private(set) var queue = DownloadQueue()
    /// Read from the store yet. Reading happens once: a download changed while it's read (one finishing in the
    /// background before the screens are up) keeps the change rather than the older saved copy.
    public private(set) var isLoaded = false
    @ObservationIgnored private let store: LocalStore

    public init(store: LocalStore) { self.store = store }

    public func load() async {
        guard !isLoaded else { return }
        let saved = await store.snapshot
        guard !isLoaded else { return }
        isLoaded = true
        // Changed while it was read: those win over their saved copies (and were saved without the others, so the
        // merged list is saved again).
        let changed = records
        records = changed + saved.downloads.filter { record in !changed.contains { $0.fileID == record.fileID } }
        queue = saved.downloadQueue ?? DownloadQueue()
        queue.reconcile(with: records)
        if !changed.isEmpty { await persist() }
    }

    /// Changes the queue now; it's saved right after (`flush` waits for that).
    @discardableResult
    public func changeQueue<T>(_ change: (inout DownloadQueue) -> T) -> T {
        let result = change(&queue)
        Task { await persist() }
        return result
    }

    /// Saves the records and the queue now.
    public func flush() async { await persist() }

    public func record(fileID: Int64) -> DownloadRecord? { records.first { $0.fileID == fileID } }

    public func upsert(_ record: DownloadRecord) async {
        if let index = records.firstIndex(where: { $0.fileID == record.fileID }) { records[index] = record } else { records.insert(record, at: 0) }
        await persist()
    }

    public func update(fileID: Int64, _ mutate: (inout DownloadRecord) -> Void) async {
        guard let index = records.firstIndex(where: { $0.fileID == fileID }) else { return }
        mutate(&records[index])
        await persist()
    }

    /// Download progress. Delegate callbacks can arrive out of order, so a late progress report never turns a
    /// finished, paused, stopped or connection-waiting download back into a running one.
    public func progress(fileID: Int64, _ value: Double) async {
        guard let index = records.firstIndex(where: { $0.fileID == fileID }) else { return }
        switch records[index].state {
        case .queued, .preparing, .downloading, .converting: break
        default: return
        }
        records[index].state = .downloading(progress: value)
        // It downloads again: put.io's earlier refusals of it no longer count.
        queue.madeProgress(fileID: fileID)
        await persist()
    }

    /// Finished downloads, newest first.
    public var finished: [DownloadRecord] {
        records.filter { if case .done = $0.state { true } else { false } }
    }

    /// Downloads saved with less than the library now knows (no title match, or a season-pack episode saved without
    /// its episode number by earlier builds) take the library's details. The downloaded copy itself is untouched.
    public func adopt(_ entries: [LibraryEntry]) async {
        var changed = false
        for index in records.indices {
            let record = records[index]
            guard record.tmdbID == nil || (record.kind == .tv && record.episode == nil),
                  let match = entries.first(where: { $0.id == record.fileID })?.match,
                  match.tmdbID != record.tmdbID || match.episode != record.episode else { continue }
            records[index] = DownloadRecord(fileID: record.fileID, title: match.title.isEmpty ? record.title : match.title,
                                            posterPath: match.posterPath ?? record.posterPath, tmdbID: match.tmdbID,
                                            kind: match.mediaType, season: match.season, episode: match.episode,
                                            state: record.state)
            changed = true
        }
        if changed { await persist() }
    }

    public func remove(fileID: Int64) async {
        records.removeAll { $0.fileID == fileID }
        queue.remove(fileID: fileID)
        await persist()
    }

    // MARK: One download per title

    /// The download that holds `entry`'s title on this device (finished, or on its way): its own, else another copy's
    /// (a finished one first). Nothing new starts for the title while there is one.
    public func holder(for entry: LibraryEntry) -> DownloadRecord? {
        if let own = record(fileID: entry.id), own.state.holdsTitle { return own }
        let key = DownloadKey.of(entry)
        let copies = records.filter { $0.key == key && $0.state.holdsTitle }
        return copies.first { if case .done = $0.state { true } else { false } } ?? copies.first
    }

    /// What a download button for `entry` shows: the title's holder, else the entry's own failed or removed download.
    public func shown(for entry: LibraryEntry) -> DownloadRecord? { holder(for: entry) ?? record(fileID: entry.id) }

    /// The title starts again with `fileID`: other copies' failed or removed downloads of it go (one record per title).
    /// Returns them, so what they left behind can be deleted.
    public func dropStale(of key: DownloadKey, keeping fileID: Int64) async -> [DownloadRecord] {
        let stale = records.filter { $0.fileID != fileID && $0.key == key && !$0.state.holdsTitle }
        guard !stale.isEmpty else { return [] }
        let ids = Set(stale.map(\.fileID))
        records.removeAll { ids.contains($0.fileID) }
        await persist()
        return stale
    }

    /// Finished downloads whose files are gone (`isMissing`) become `.removed`. Returns their file ids.
    public func markRemoved(where isMissing: (DownloadRecord) -> Bool) async -> [Int64] {
        var removed: [Int64] = []
        for index in records.indices {
            guard case .done = records[index].state, isMissing(records[index]) else { continue }
            records[index].state = .removed
            removed.append(records[index].fileID)
        }
        if !removed.isEmpty { await persist() }
        return removed
    }

    /// At launch: finished downloads whose files are gone become `.removed` first, then duplicate copies collapse, so
    /// a copy that's gone is never the one kept over a copy still on the device.
    public func tidyFinished(isMissing: (DownloadRecord) -> Bool, bytes: [Int64: Int64],
                             lastPlayed: [Int64: Date]) async -> (removed: [Int64], dropped: [DownloadRecord]) {
        let removed = await markRemoved(where: isMissing)
        let dropped = await collapseDuplicates(bytes: bytes, lastPlayed: lastPlayed)
        return (removed, dropped)
    }

    /// Two or more finished copies of one title (from before downloads were per title): the one played last stays,
    /// else the larger (`DownloadDuplicates.keep`). Returns the others, now gone from the list, so their files can be
    /// deleted. `bytes` and `lastPlayed` are by file id.
    public func collapseDuplicates(bytes: [Int64: Int64], lastPlayed: [Int64: Date]) async -> [DownloadRecord] {
        let finished = records.filter { if case .done = $0.state { true } else { false } }
        var dropped: [DownloadRecord] = []
        for copies in Dictionary(grouping: finished, by: \.key).values where copies.count > 1 {
            let summaries = copies.map { DownloadRecordSummary(fileID: $0.fileID, bytes: bytes[$0.fileID] ?? 0) }
            guard let keep = DownloadDuplicates.keep(summaries, lastPlayed: lastPlayed) else { continue }
            dropped += copies.filter { $0.fileID != keep }
        }
        guard !dropped.isEmpty else { return [] }
        let ids = Set(dropped.map(\.fileID))
        records.removeAll { ids.contains($0.fileID) }
        await persist()
        return dropped
    }

    private func persist() async {
        let snapshot = records
        let queue = queue
        await store.update {
            $0.downloads = snapshot
            $0.downloadQueue = queue
        }
    }
}

/// What the season's download button says, from how many of the season's episodes are in put.io and on the device.
public enum SeasonDownloadStatus: Equatable, Sendable {
    /// Some episodes in put.io aren't on the device yet.
    case download(count: Int, wholeSeason: Bool)
    case downloading(count: Int)
    /// Every episode of the season is on the device.
    case seasonDownloaded
    /// Everything in put.io is on the device, but the season has more episodes than that.
    case partial(downloaded: Int, total: Int)

    /// - Parameters: total = episodes in the season; inPutio = how many of them are in put.io;
    ///   downloaded / active = of those, finished and in-progress device downloads.
    public static func of(total: Int, inPutio: Int, downloaded: Int, active: Int) -> SeasonDownloadStatus {
        let missing = inPutio - downloaded - active
        if missing > 0 { return .download(count: missing, wholeSeason: missing == total) }
        if active > 0 { return .downloading(count: active) }
        if total > 0, downloaded >= total { return .seasonDownloaded }
        return .partial(downloaded: downloaded, total: total)
    }
}

extension LibraryIndex {
    /// The put.io copy of each of a season's episodes that put.io has, in `episodes` order: what "Download season"
    /// saves (downloads are put.io's). An episode only on another source (a Jellyfin server) is left out; one in both
    /// gives put.io's copy.
    public func putioEpisodes(tmdbID: Int, season: Int, episodes: [Int]) -> [LibraryEntry] {
        episodes.compactMap { episode in
            matching(tmdbID: tmdbID, season: season, episode: episode).first(where: \.isPutio)
        }
    }
}
