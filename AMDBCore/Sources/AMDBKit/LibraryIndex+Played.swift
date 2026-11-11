import AMDBCore
import Foundation

extension LibraryIndex {
    /// Movies and shows played here, for `WatchHistory`: started (30 seconds or more) or watched to the end (a show:
    /// any episode), with when they were last watched. Watched on another device with no date known here: no earlier
    /// than the file arrived in put.io (else Blast from the Past would take a movie added this week for one seen long ago).
    public var playedTitles: [WatchedTitle] {
        WatchedTitle.merged(entries.compactMap { entry in
            guard let match = entry.match else { return nil }
            let finished = isWatched(entry)
            guard finished || resumeSeconds(for: entry) >= 30 else { return nil }
            let item = CatalogItem(tmdbID: match.tmdbID, mediaType: match.mediaType, title: match.title, posterPath: match.posterPath,
                                   backdropPath: match.backdropPath, year: match.year)
            return WatchedTitle(title: FeedTitle(item), rating: nil, lastSeen: watchedAt(fileID: entry.id) ?? entry.file.createdDate,
                                finished: finished)
        })
    }

    /// Movies and shows seen (their title marks: a movie, any episode) with no file left in the library, for
    /// `WatchHistory`: known only by their TMDB id (no name or picture: `WatchHistory` looks them up), seen through.
    public var seenTitlesNotInLibrary: [WatchedTitle] {
        guard !titleMarks.isEmpty else { return [] }
        let held = Set(entries.compactMap { $0.match.map { "\($0.mediaType.rawValue)-\($0.tmdbID)" } })
        var seen: [String: WatchedTitle] = [:]
        for (key, mark) in titleMarks where mark.watched {
            guard let title = TitleMarks.parse(key) else { continue }
            let id = "\(title.kind.rawValue)-\(title.tmdbID)"
            guard !held.contains(id) else { continue }
            // A mark with no date known (played on a server) says nothing about when.
            let lastSeen = mark.at > Date(timeIntervalSince1970: 0) ? mark.at : nil
            let item = CatalogItem(tmdbID: title.tmdbID, mediaType: title.kind, title: "", posterPath: nil, backdropPath: nil, year: nil)
            let watched = WatchedTitle(title: FeedTitle(item), rating: nil, lastSeen: lastSeen, finished: true)
            seen[id] = seen[id].map { $0.combined(with: watched) } ?? watched
        }
        return seen.values.sorted { ($0.lastSeen ?? .distantPast, $0.id) > ($1.lastSeen ?? .distantPast, $1.id) }
    }
}
