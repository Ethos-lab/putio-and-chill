import AMDBCore
import Foundation
import Observation

public enum SeasonMark: Sendable, Equatable {
    case inPutio
    /// "42% · 5.1 MB/s" for a season download; nil when some of its episodes are downloading on their own.
    case downloading(String?)
}

/// What the title page offers for a movie, a season or an episode: play what's already in a source (put.io or a
/// server), or Get it into put.io.
public enum TitleAction: Equatable, Sendable {
    /// Not in any of the user's sources: Get & Watch.
    case get
    case play(LibraryEntry)
    case resume(LibraryEntry, seconds: Int)
    case downloading(TrackedTransfer)
    case failed(TrackedTransfer)
}

@Observable @MainActor
public final class TitleModel {
    public let item: CatalogItem
    public private(set) var detail: TitleDetail?
    public private(set) var episodes: [Episode] = []
    public private(set) var selectedSeason: Int?
    /// A season was picked by hand (or asked for by an Up Next card): following the watched season stops.
    @ObservationIgnored private var seasonChosen = false
    public private(set) var error: AppError?
    /// A load is under way (the first, or "Try Again" after an error).
    public private(set) var isLoading = false
    public private(set) var ratings: Ratings?
    /// IMDb score per episode number for the selected season.
    public private(set) var episodeRatings: [Int: EpisodeRating] = [:]

    private let catalog: any CatalogService
    private let library: LibraryIndex
    private let transfers: TransferMonitor
    /// (IMDb id if TMDB has one, TMDB id, kind) → scores.
    private let ratingsProvider: (@MainActor (String?, Int, MediaKind) async -> Ratings?)?
    private let episodeRatingsProvider: (@MainActor (String, Int) async -> [Int: EpisodeRating])?

    /// The episode the page was opened for (an Up Next card): its season is shown first.
    public let focus: EpisodeKey?

    public init(item: CatalogItem, catalog: any CatalogService, library: LibraryIndex, transfers: TransferMonitor,
                focus: EpisodeKey? = nil,
                ratings: (@MainActor (String?, Int, MediaKind) async -> Ratings?)? = nil,
                episodeRatings: (@MainActor (String, Int) async -> [Int: EpisodeRating])? = nil) {
        self.item = item
        self.focus = focus
        self.catalog = catalog
        self.library = library
        self.transfers = transfers
        self.ratingsProvider = ratings
        self.episodeRatingsProvider = episodeRatings
    }

    public func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        error = nil
        do {
            let loaded = try await catalog.detail(item.mediaType, id: item.tmdbID)
            detail = loaded
            error = nil
            if let ratingsProvider {
                // Without an IMDb id (common for newer shows) the lookup goes by TMDB id instead.
                ratings = await ratingsProvider(loaded.imdbID, item.tmdbID, item.mediaType)
            }
            if item.mediaType == .tv, let first = loaded.seasons.first?.number {
                // The season asked for (an Up Next card), else the one being watched or up next, else the first.
                let asked = (focus?.season).flatMap { season in loaded.seasons.contains { $0.number == season } ? season : nil }
                if asked != nil { seasonChosen = true }
                let watching = watchingSeason.flatMap { season in loaded.seasons.contains { $0.number == season } ? season : nil }
                await show(season: asked ?? watching ?? first)
            }
        } catch let failure as AppError {
            error = failure
        } catch {
            self.error = .transport(error.localizedDescription)
        }
    }

    /// The season of the episode being watched or up next (nil when nothing of the show has been watched).
    public var watchingSeason: Int? {
        switch library.watchingCard(tmdbID: item.tmdbID) {
        case let .resume(entry)?: entry.match?.season
        case let .upNext(card)?: card.season
        case nil: nil
        }
    }

    /// Moves to the season being watched once it's known (the page can open before the library has worked out
    /// where you are), unless a season was picked by hand or asked for.
    public func followWatchingSeason() async {
        guard !seasonChosen, let seasons = detail?.seasons, let season = watchingSeason, season != selectedSeason,
              seasons.contains(where: { $0.number == season }) else { return }
        await show(season: season)
    }

    /// A season picked by hand: the page stays on it.
    public func selectSeason(_ number: Int) async {
        seasonChosen = true
        await show(season: number)
    }

    private func show(season number: Int) async {
        selectedSeason = number
        episodeRatings = [:]
        async let loadedRatings = seasonRatings(number)
        let loaded = (try? await catalog.season(tvID: item.tmdbID, number: number)) ?? []
        let scores = await loadedRatings
        // A newer season pick wins over a slow response for an older one.
        guard selectedSeason == number else { return }
        episodes = loaded
        episodeRatings = scores
    }

    private func seasonRatings(_ number: Int) async -> [Int: EpisodeRating] {
        guard let episodeRatingsProvider, let imdbID = detail?.imdbID else { return [:] }
        return await episodeRatingsProvider(imdbID, number)
    }

    /// One source's copy of a title, for the "Play from" menu.
    public struct PlayChoice: Equatable, Sendable {
        public let source: SourceKey?
        public let sourceName: String
        public let entry: LibraryEntry
    }

    /// Where the title (or one episode) can be played from: one entry per source, in Settings order (put.io first,
    /// then servers in the order added). A source with several copies offers the one furthest along.
    public func playChoices(season: Int? = nil, episode: Int? = nil) -> [PlayChoice] {
        // An entry with no source (another source's title known only from another device's play log) can't be played.
        let hits = library.matching(tmdbID: item.tmdbID, season: season, episode: episode).filter { $0.sourceKey != nil }
        let order = library.sources.map(\.key)
        var groups: [(key: SourceKey?, entries: [LibraryEntry])] = []
        for entry in hits {
            let key = entry.sourceKey
            if let index = groups.firstIndex(where: { $0.key == key }) {
                groups[index].entries.append(entry)
            } else {
                groups.append((key, [entry]))
            }
        }
        func rank(_ key: SourceKey?) -> Int { key.flatMap { order.firstIndex(of: $0) } ?? Int.max }
        return groups.sorted { rank($0.key) < rank($1.key) }.compactMap { group in
            guard let best = group.entries.max(by: { library.resumeSeconds(for: $0) < library.resumeSeconds(for: $1) }) else { return nil }
            let name = library.sources.first { $0.key == group.key }?.displayName ?? "put.io"
            return PlayChoice(source: group.key, sourceName: name, entry: best)
        }
    }

    /// The choice Play uses: the most recently played source's copy, else the first in Settings order.
    public func defaultChoice(season: Int? = nil, episode: Int? = nil) -> PlayChoice? {
        let choices = playChoices(season: season, episode: episode)
        let played = choices.filter { library.hasBeenPlayed($0.entry) }
        guard var best = played.first else { return choices.first }
        for next in played.dropFirst() where library.watchedLater(next.entry, best.entry) { best = next }
        return best
    }

    public func action(season: Int? = nil, episode: Int? = nil) -> TitleAction {
        if let transfer = transfers.latest(tmdbID: item.tmdbID, season: season, episode: episode) {
            switch transfer.phase {
            case .failed: return .failed(transfer)
            case .completed where transfer.playableFile != nil: break
            default: return .downloading(transfer)
            }
        }
        // An entry with no source (another source's title known only from another device's play log) can't be played.
        let hits = library.matching(tmdbID: item.tmdbID, season: season, episode: episode).filter { $0.sourceKey != nil }
        // The copy watched last (another may have been started before it: switching versions), else the default
        // source's copy (`defaultChoice`: the most recently played source, else the first in Settings order).
        guard let best = library.lastWatchedCopy(hits) ?? defaultChoice(season: season, episode: episode)?.entry else {
            return .get
        }
        let seconds = library.resumeSeconds(forTitleOf: best)
        // A position in the credits (put.io's, from another device) is watched: play it from the start.
        return seconds >= 30 && !library.isWatched(best) ? .resume(best, seconds: seconds) : .play(best)
    }

    /// How many episodes TMDB lists for `season` (nil when it doesn't say), for a season pack's size limit.
    public func episodeCount(season: Int?) -> Int? {
        guard let season, let count = detail?.seasons.first(where: { $0.number == season })?.episodeCount, count > 0 else { return nil }
        return count
    }

    /// Whether every aired episode of the selected season is in put.io (Get season is pointless then). Any one
    /// missing, or deleted later, makes it false again.
    public func isSeasonInPutio(_ season: Int, today: Date = Date()) -> Bool {
        guard selectedSeason == season else { return false }
        let aired = airedEpisodes(today: today)
        guard !aired.isEmpty else { return false }
        // put.io's copies only: a season that's on a media server can still be got into put.io.
        return aired.allSatisfy { episode in
            library.matching(tmdbID: item.tmdbID, season: season, episode: episode.number).contains(where: \.isPutio)
        }
    }

    /// Whether every episode of `season` has been watched (any source's copy). The selected season counts its aired
    /// episodes; another season, TMDB's episode count.
    public func isSeasonWatched(_ season: Int, today: Date = Date()) -> Bool {
        // Seen on any copy, or (no file of it left) by its mark.
        let watched = library.watchedEpisodes(tmdbID: item.tmdbID, season: season)
        guard !watched.isEmpty else { return false }
        if selectedSeason == season, !episodes.isEmpty {
            let aired = airedEpisodes(today: today)
            return !aired.isEmpty && aired.allSatisfy { watched.contains($0.number) }
        }
        guard let count = episodeCount(season: season) else { return false }
        return watched.count >= count
    }

    /// Which of "Mark Season as Watched" / "Mark Season as Unwatched" a season offers: any episode of it watched;
    /// every one watched as its tick says (`isSeasonWatched`).
    public func seasonWatchState(_ season: Int, today: Date = Date()) -> WatchedState {
        WatchedState(any: !library.watchedEpisodes(tmdbID: item.tmdbID, season: season).isEmpty,
                     all: isSeasonWatched(season, today: today))
    }

    /// The selected season's episodes that have aired by `today` (no date counts as aired).
    private func airedEpisodes(today: Date) -> [Episode] { Self.aired(episodes, today: today) }

    /// The episodes that have aired by `today` (no date counts as aired).
    public nonisolated static func aired(_ episodes: [Episode], today: Date) -> [Episode] {
        let day = CuratedList.day(today, plus: 0)
        return episodes.filter { episode in episode.airDate.map { $0.isEmpty || $0 <= day } ?? true }
    }

    /// A season's aired episode numbers, for Mark Season as Watched: the selected season's as shown, another's as
    /// TMDB lists them (none when it doesn't answer: the library's own episodes still get marked).
    public func airedEpisodeNumbers(season: Int, today: Date = Date()) async -> [Int] {
        if selectedSeason == season, !episodes.isEmpty { return airedEpisodes(today: today).map(\.number) }
        let loaded = (try? await catalog.season(tvID: item.tmdbID, number: season)) ?? []
        return Self.aired(loaded, today: today).map(\.number)
    }

    /// The selected season's aired episode numbers as shown (none before they're loaded).
    public func airedEpisodeNumbers(today: Date = Date()) -> [Int] { airedEpisodes(today: today).map(\.number) }

    /// A season's mark: downloading (a season download's progress, or nil text when only some of its episodes are),
    /// or all in put.io. The selected season counts its aired episodes; another season, TMDB's episode count.
    public func seasonMark(_ season: Int) -> SeasonMark? {
        if let pack = transfers.season(tmdbID: item.tmdbID, season: season) { return .downloading(pack.statusText) }
        if transfers.tracked.contains(where: { $0.pending.tmdbID == item.tmdbID && $0.pending.season == season && !$0.notified }) {
            return .downloading(nil)
        }
        if selectedSeason == season { return isSeasonInPutio(season) ? .inPutio : nil }
        guard let count = episodeCount(season: season) else { return nil }
        let have = Set(library.matching(tmdbID: item.tmdbID, season: season).filter(\.isPutio).compactMap { $0.match?.episode })
        return have.count >= count ? .inPutio : nil
    }

    /// What to search sources for. Needs the title's details (loaded by `load`), not an IMDb id: shows TMDB has no
    /// IMDb id for are searched by title. nil only before the details arrive, or for a show with no season picked.
    public func query(season: Int? = nil, episode: Int? = nil) -> MediaQuery? {
        guard let detail else { return nil }
        let title = detail.item.title.isEmpty ? item.title : detail.item.title
        guard !title.isEmpty else { return nil }
        let imdbID = detail.imdbID
        switch (item.mediaType, season, episode) {
        case (.tv, let season?, let episode?): return .episode(imdbID: imdbID, title: title, season: season, episode: episode)
        case (.tv, let season?, nil): return .season(imdbID: imdbID, title: title, season: season)
        case (.movie, _, _): return .movie(imdbID: imdbID, title: title, year: detail.item.year)
        default: return nil
        }
    }

    /// What to tell the user when `query` is nil (the page is still loading, or failed to).
    public var queryUnavailableMessage: String {
        error == nil ? "Still loading this title. Try again in a moment." : "Couldn't load this title, so there's nothing to search for. Check your connection and try again."
    }

    public func target(season: Int? = nil, episode: Int? = nil) -> TransferTarget {
        TransferTarget(tmdbID: item.tmdbID, kind: item.mediaType, title: detail?.item.title ?? item.title,
                       posterPath: item.posterPath, backdropPath: item.backdropPath, season: season, episode: episode)
    }
}
