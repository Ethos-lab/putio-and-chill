import AMDBCore
import Foundation

extension AppModel {
    /// What Surprise Me never offers: what was watched (IMDb, played here), titles marked seen, and titles this profile
    /// rated in the app (an episode's rating counts for its show). As `CatalogItem.id`s.
    public func surpriseSeen() -> Set<String> {
        var ids = Set(watchedTitles().map(\.id))
        func add(_ key: String) {
            guard let title = TitleMarks.parse(key) else { return }
            ids.insert("\(title.kind.rawValue)-\(title.tmdbID)")
        }
        for (key, mark) in library.titleMarks where mark.watched { add(key) }
        for (key, rating) in ratings where rating.value != nil { add(key) }
        return ids
    }

    /// "Seen it": marks the movie, or the whole show, watched for this profile (saved with it like any title mark).
    public func markSeen(_ item: CatalogItem, now: Date = Date()) {
        // The built-in Guest keeps no marks.
        guard !isGuest else { return }
        let key = item.mediaType == .tv ? TitleMarks.showKey(tmdbID: item.tmdbID)
            : TitleMarks.key(tmdbID: item.tmdbID, kind: item.mediaType, season: nil, episode: nil)
        guard let key else { return }
        library.markTitleSeen(key: key, at: now)
    }

    /// The first roll waits for a watch history read already running, at most `limit`.
    public func waitForWatchHistory(atMost limit: Duration = .seconds(3)) async {
        let deadline = ContinuousClock.now + limit
        while watchHistory.isLoading, ContinuousClock.now < deadline, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
    }
}
