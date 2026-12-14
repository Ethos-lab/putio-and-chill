import AMDBCore
import Foundation

/// "Mark as Watched" / "Mark as Unwatched" by hand (`MarkTarget`), and following another device's: seen belongs to the
/// title (`TitleMarks`), positions stay per file. Watched is what finishing playback writes; unwatched is an unwatched
/// mark (newer than anything watched before it, so no older copy or replayed play marks it again) and every copy's
/// position cleared.
extension LibraryIndex {
    /// Marks `target` watched or unwatched for the profile, as of `now`: its titles' marks, and the positions of every
    /// copy the library has of them (finished; or cleared, also of a copy only started). Returns those copies (for the
    /// finished list, the watch log, put.io and the servers: `sendWatched`). A movie or an episode is marked anew either
    /// way; a season or a show skips its episodes already as asked (they keep their dates), so marking the rest of a
    /// partly watched season touches only the rest. The built-in Guest's library keeps nothing: nothing changes.
    @discardableResult
    public func setWatched(_ watched: Bool, _ target: MarkTarget, now: Date = Date()) -> [LibraryEntry] {
        guard !keepsWatchStateInMemory else { return [] }
        // To the millisecond, as the profile file keeps it: the cleared positions and the unwatched marks are of the
        // same moment there, which is how another device tells an unwatch from a plain 0 (`noteProfileCopy`).
        let at = ProfileFile.rounded(now)
        var marks = titleMarks
        var copies: [LibraryEntry] = []
        for key in markKeys(target, watched: watched) {
            marks[key] = TitleMark(watched: watched, at: at)
            copies += entries.filter { TitleMarks.key($0.match) == key }
        }
        if case let .show(tmdbID, _) = target { marks[TitleMarks.showKey(tmdbID: tmdbID)] = TitleMark(watched: watched, at: at) }
        for entry in copies {
            let pending = followsSharedWatchState && SourceID.isPutio(entry.id)
            if watched {
                positions[entry.id] = WatchProgress(seconds: 0, at: at, source: .device, watchedAt: at, pending: pending,
                                                    finishedAt: at)
            } else {
                positions[entry.id] = WatchProgress(seconds: 0, at: at, source: .device, watchedAt: positions[entry.id]?.watchedAt,
                                                    pending: pending)
                sourcePlayed.remove(entry.id)
            }
        }
        guard marks != titleMarks || !copies.isEmpty else { return [] }
        if marks != titleMarks { titleMarks = marks }
        Task { await persist() }
        return copies
    }

    /// The main profile's marks go where its watch state is kept: put.io's start-from is cleared (put.io keeps no
    /// watched flag), and Plex and Jellyfin mark the copies played or unplayed. Another profile's stay its own.
    public func sendWatched(_ watched: Bool, copies: [LibraryEntry]) async {
        guard followsSharedWatchState, !copies.isEmpty else { return }
        if copies.contains(where: { SourceID.isPutio($0.id) }) { await sendPending() }
        for entry in copies where entry.sourceKey != .putio {
            guard let source = source(for: entry) else { continue }
            await source.setPlayed(watched, for: entry)
        }
    }

    /// The title keys a mark of `target` is about. Watched: what isn't watched yet; unwatched: what's watched.
    private func markKeys(_ target: MarkTarget, watched: Bool) -> [String] {
        switch target {
        case let .movie(tmdbID):
            return TitleMarks.key(tmdbID: tmdbID, kind: .movie, season: nil, episode: nil).map { [$0] } ?? []
        case let .episode(key):
            return TitleMarks.key(tmdbID: key.tmdbID, kind: .tv, season: key.season, episode: key.episode).map { [$0] } ?? []
        case let .season(tmdbID, season, episodes):
            let seen = watchedEpisodes(tmdbID: tmdbID, season: season)
            let numbers = watched
                ? Set(episodes).union(matching(tmdbID: tmdbID, season: season).compactMap { $0.match?.episode }).subtracting(seen)
                : seen
            return numbers.sorted().compactMap { TitleMarks.key(tmdbID: tmdbID, kind: .tv, season: season, episode: $0) }
        case let .show(tmdbID, episodes):
            var all = Set(episodes.filter { $0.tmdbID == tmdbID }.map { EpisodeNumber(season: $0.season, episode: $0.episode) })
            for entry in matching(tmdbID: tmdbID) where entry.match?.mediaType == .tv {
                if let season = entry.match?.season, let episode = entry.match?.episode {
                    all.insert(EpisodeNumber(season: season, episode: episode))
                }
            }
            for (key, mark) in titleMarks where mark.watched {
                guard let title = TitleMarks.parse(key), title.kind == .tv, title.tmdbID == tmdbID, let season = title.season,
                      let episode = title.episode else { continue }
                all.insert(EpisodeNumber(season: season, episode: episode))
            }
            var seen: [Int: Set<Int>] = [:]
            func isSeen(_ number: EpisodeNumber) -> Bool {
                if seen[number.season] == nil { seen[number.season] = watchedEpisodes(tmdbID: tmdbID, season: number.season) }
                return seen[number.season]?.contains(number.episode) == true
            }
            return all.filter { isSeen($0) != watched }.sorted().compactMap {
                TitleMarks.key(tmdbID: tmdbID, kind: .tv, season: $0.season, episode: $0.episode)
            }
        }
    }

    /// Another device marked a title unwatched at `at` (its watch log's entry, or its profile file's cleared position):
    /// the title's mark, when nothing newer is known; and the positions of `fileID` and every copy of the title here
    /// watched or started before then, cleared. Saved by its callers (`noteOtherDevices`, `noteProfileCopy`), once for
    /// all they took in: a replayed entry that changes nothing writes nothing more.
    func followUnwatched(key: String?, fileID: Int64, at: Date) {
        let at = ProfileFile.rounded(at)
        if let key {
            var marks = titleMarks
            if TitleMarks.note(TitleMark(watched: false, at: at), for: key, in: &marks) { titleMarks = marks }
        }
        var ids = Set(key.map { key in entries.filter { TitleMarks.key($0.match) == key }.map(\.id) } ?? [])
        ids.insert(fileID)
        for id in ids {
            guard let current = positions[id] else {
                // Watched only by what a server says: it's cleared too.
                if playedOnlyOnServer(id) || id == fileID {
                    positions[id] = WatchProgress(seconds: 0, at: at, source: .otherDevice)
                    sourcePlayed.remove(id)
                }
                continue
            }
            guard current.at < at, current.isWatched || current.seconds > 0 else { continue }
            positions[id] = WatchProgress(seconds: 0, at: at, source: .otherDevice, watchedAt: current.watchedAt)
        }
    }

    // MARK: State

    /// A movie: watched on any copy (`isWatched`), or by its mark when the library has none. `any` and `all` agree.
    public func movieWatchState(tmdbID: Int) -> WatchedState {
        let copies = matching(tmdbID: tmdbID).filter { $0.match?.mediaType == .movie }
        let watched = copies.isEmpty ? hasWatchedMark(tmdbID: tmdbID, kind: .movie) : copies.contains(where: isWatched)
        return WatchedState(any: watched, all: watched)
    }

    /// A whole show: any episode seen (or the show marked seen); all when every episode the library has is (as its
    /// Library card's ✓ says), or, with none in the library, the show is marked seen.
    public func showWatchState(tmdbID: Int) -> WatchedState {
        let showMark = titleMarks[TitleMarks.showKey(tmdbID: tmdbID)]?.watched == true
        let copies = matching(tmdbID: tmdbID).filter { $0.match?.mediaType == .tv && $0.match?.episode != nil }
        let anyEpisode = copies.contains(where: isWatched) || titleMarks.contains { key, mark in
            guard mark.watched, let title = TitleMarks.parse(key) else { return false }
            return title.kind == .tv && title.tmdbID == tmdbID && title.episode != nil
        }
        let all = copies.isEmpty ? showMark : copies.allSatisfy(isWatched)
        return WatchedState(any: anyEpisode || showMark, all: all)
    }
}

/// A season and episode number, ordered.
private struct EpisodeNumber: Hashable, Comparable {
    let season: Int
    let episode: Int
    static func < (a: Self, b: Self) -> Bool { (a.season, a.episode) < (b.season, b.episode) }
}
