import AMDBCore
import Foundation

extension LibraryIndex {
    /// Movies and shows played here, for `WatchHistory`: started (30 seconds or more) or watched to the end (a show:
    /// any episode), with when they were last watched.
    public var playedTitles: [WatchedTitle] {
        WatchedTitle.merged(entries.compactMap { entry in
            guard let match = entry.match else { return nil }
            let finished = isWatched(entry)
            guard finished || resumeSeconds(for: entry) >= 30 else { return nil }
            let item = CatalogItem(tmdbID: match.tmdbID, mediaType: match.mediaType, title: match.title, posterPath: match.posterPath,
                                   backdropPath: match.backdropPath, year: match.year)
            return WatchedTitle(title: FeedTitle(item), rating: nil, lastSeen: watchedAt(fileID: entry.id), finished: finished)
        })
    }
}
