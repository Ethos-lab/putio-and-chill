import AMDBCore
import Foundation

/// What "Mark as Watched" / "Mark as Unwatched" is about.
public enum MarkTarget: Sendable, Equatable {
    case movie(tmdbID: Int)
    case episode(EpisodeKey)
    /// A season: `episodes` (its aired ones, as far as the page knows them), and every episode of it the library has
    /// (watched) or the profile has seen (unwatched).
    case season(tmdbID: Int, season: Int, episodes: [Int])
    /// A whole show, every episode: `episodes` (every season's aired ones; `AppModel.setWatched` asks TMDB when none
    /// are given), and every episode the library has (watched) or the profile has seen (unwatched); and the show
    /// itself (`TitleMarks.showKey`).
    case show(tmdbID: Int, episodes: [EpisodeKey] = [])
}

/// Whether some or all of a movie, season or show is watched: which of "Mark … as Watched" and "Mark … as
/// Unwatched" a menu offers (both for a season or show that's partly watched).
public struct WatchedState: Sendable, Equatable {
    public let any: Bool
    public let all: Bool

    public init(any: Bool, all: Bool) { self.any = any; self.all = all }

    /// "Mark … as Watched": unless every part of it is.
    public var offersWatched: Bool { !all }
    /// "Mark … as Unwatched": when any part of it is.
    public var offersUnwatched: Bool { any }
}

/// A show's episodes as TMDB lists them, for Mark as Watched on the whole show.
public enum ShowEpisodes {
    /// Every season's episodes that have aired by `today` (no date counts as aired), specials (season 0) aside.
    /// Empty when TMDB doesn't answer; a season it doesn't answer for is left out.
    public static func aired(tmdbID: Int, catalog: any CatalogService, today: Date = Date()) async -> [EpisodeKey] {
        guard let detail = try? await catalog.detail(.tv, id: tmdbID) else { return [] }
        var keys: [EpisodeKey] = []
        for season in detail.seasons where season.number > 0 {
            guard let episodes = try? await catalog.season(tvID: tmdbID, number: season.number) else { continue }
            keys += TitleModel.aired(episodes, today: today).map { EpisodeKey(tmdbID: tmdbID, season: season.number, episode: $0.number) }
        }
        return keys
    }
}

extension AppModel {
    /// Watch-log entries one mark writes at most (the latest episodes first): the log keeps only `WatchLog.limit`
    /// plays, the ones Continue Watching orders by, and a whole show's marks would push them all out. The profile's
    /// file carries every mark and position to the other devices anyway.
    public static let markLogLimit = 10

    /// "Mark as Watched" (`watched`) or "Mark as Unwatched", for this profile. Watched: the same as finishing playback
    /// (a watched mark, the finished position, the finished list for auto-clean, a watch-log entry). Unwatched: an
    /// unwatched mark, every copy's position cleared, off the finished list, and a watch-log entry with watched =
    /// false so the profile's other devices follow. The main profile's also clear put.io's start-from and mark the
    /// copies played or unplayed on Plex and Jellyfin. Guest keeps nothing: refused. Kids profiles mark their own.
    public func setWatched(_ watched: Bool, _ target: MarkTarget, now: Date = Date()) async {
        guard !isGuest else { return }
        var target = target
        if watched, case let .show(tmdbID, episodes) = target, episodes.isEmpty, let catalog {
            target = .show(tmdbID: tmdbID, episodes: await ShowEpisodes.aired(tmdbID: tmdbID, catalog: catalog, today: now))
            // Another profile picked while TMDB answered: not its mark.
            guard !isGuest else { return }
        }
        let copies = library.setWatched(watched, target, now: now)
        let ids = Set(copies.map(\.id))
        if !ids.isEmpty {
            await store.update { state in
                if watched {
                    for id in ids where !state.finished.contains(where: { $0.fileID == id }) {
                        state.finished.append(FinishedFile(fileID: id, at: now))
                    }
                } else {
                    state.finished.removeAll { ids.contains($0.fileID) }
                }
            }
        }
        // The shared play log is put.io's (its ids mean the same on every device), as for a play.
        let at = ProfileFile.rounded(now)
        let logged = copies.filter(\.isPutio).sorted { a, b in
            (a.match?.season ?? 0, a.match?.episode ?? 0, a.id) > (b.match?.season ?? 0, b.match?.episode ?? 0, b.id)
        }.prefix(Self.markLogLimit)
        watchLog.record(logged.map { entry in
            let match = entry.match
            return WatchLogEntry(fileID: entry.id, name: entry.file.name, tmdbID: match?.tmdbID, kind: match?.mediaType,
                                 season: match?.season, episode: match?.episode, title: match?.title,
                                 posterPath: match?.posterPath, seconds: 0,
                                 duration: library.duration(fileID: entry.id) ?? entry.file.duration, at: at, watched: watched ? true : nil,
                                 unwatched: watched ? nil : true)
        })
        await library.sendWatched(watched, copies: copies)
    }
}
