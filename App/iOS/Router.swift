import AMDBCore
import AMDBKit
import Observation
import SwiftUI

enum AppTab: String, CaseIterable, Identifiable {
    case home, movies, tv, upcoming, search, library

    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: "Home"
        case .movies: "Movies"
        case .tv: "TV"
        case .upcoming: "Coming Up"
        case .search: "Search"
        case .library: "Library"
        }
    }
    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .movies: "film"
        case .tv: "tv"
        case .upcoming: "calendar"
        case .search: "magnifyingglass"
        case .library: "square.stack.fill"
        }
    }
}

/// Screens that can be pushed onto a tab's navigation stack.
enum Route: Hashable {
    case title(CatalogItem)
    /// A show's page on one episode (an Up Next card for an episode that isn't in put.io).
    case episode(CatalogItem, EpisodeKey)
    case chart(IMDbChart)
    case person(Int)
    case collection(Int)
    case myList
    case downloads
    case files(FilesFolder)
    case trash
    case imdbWatchlist
    /// MDBList (Movies and TV tabs): every chart and list for a kind, one chart, one list.
    case mdbLists(MediaKind)
    case mdbChart(MDBListChart, MediaKind)
    case mdbList(MDBList)
}

struct NextEpisode: Hashable {
    let query: MediaQuery?
    let target: TransferTarget
    let label: String
}

/// Where a video plays from when it has been downloaded.
enum PlaybackSource {
    /// The download if there is one and Settings prefers downloads, else stream.
    case automatic, device, stream
}

struct PlayerRequest: Identifiable {
    /// What plays, from any source (put.io, a Jellyfin server).
    let entry: LibraryEntry
    let title: String
    /// Where to start; put.io's newest position is looked up before playing unless `startOver`.
    var resumeFrom: Int
    let played: PlayedTitle?
    let next: NextEpisode?
    var season: Int? = nil
    var episode: Int? = nil
    var source: PlaybackSource = .automatic
    /// Start exactly at `resumeFrom` (Start Over, demo screens), whatever position put.io has.
    var exactStart = false
    /// One per request, not the file's id: playing the same file again (Start Over, a widget tap while it's in
    /// Picture in Picture, a second tap just after closing) has to count as a new request to start at all.
    let id = UUID()

    var file: PutioFile { entry.file }

    var subtitleContext: SubtitleContext {
        SubtitleContext(fileID: file.id, fileName: file.name, title: played?.title ?? title, tmdbID: played?.tmdbID,
                        kind: played?.kind, season: season, episode: episode)
    }
}

struct VersionsRequest: Identifiable {
    let id = UUID()
    let query: MediaQuery
    let target: TransferTarget?
    let playNow: [LibraryEntry]
    /// Why the app couldn't pick one itself (shown at the top).
    var note: String? = nil
}

enum Banner: Identifiable, Equatable {
    case ready(TrackedTransfer)
    case failed(TrackedTransfer)

    var transfer: TrackedTransfer {
        switch self {
        case let .ready(transfer), let .failed(transfer): transfer
        }
    }
    var id: Int64 { transfer.id }
}

/// A source added from a signed-out card (`Router.addSource`).
enum AddSourceSheet: String, Identifiable {
    case jellyfin, plex, webdav
    var id: String { rawValue }
}

@Observable @MainActor
final class Router {
    var tab: AppTab = .home
    var homePath: [Route] = []
    var moviesPath: [Route] = []
    var tvPath: [Route] = []
    var searchPath: [Route] = []
    var upcomingPath: [Route] = []
    var libraryPath: [Route] = []
    var versions: VersionsRequest?
    /// Get found the episode missing or weak and asks about its season (`SeasonQuestion`).
    var seasonQuestion: SeasonQuestion?
    /// Fix Match for library files (from a Library card or a Files row).
    var fixMatch: FixMatchRequest?
    /// Set to start playback; cleared when the player closes.
    var player: PlayerRequest?
    /// Shown before playback when there is a saved position.
    var resumePrompt: PlayerRequest?
    /// "How was it?" (`RatingCard`): asked once the player has closed on a title watched in that play, or opened from
    /// a title page's rating.
    var ratingPrompt: RatingPrompt?
    /// "How was it?" asked while something else was presented over the app (a second sheet wouldn't show): `MainView`
    /// shows it once that has closed.
    var ratingWaiting: RatingPrompt?
    var banner: Banner?
    var countdown: TrackedTransfer?
    var showSettings = false
    var showSurprise = false
    var showBlast = false
    /// Who's watching?, from the avatar at the top.
    var showProfiles = false
    /// Who's watching? is up over the app because the app asks (until the picked profile is switched to).
    var picking = false
    /// Short confirmation shown at the top (e.g. "Cleaned up 2 finished movies").
    var toast: String?
    /// TMDB id of the title page on screen; a ready transfer for it counts down instead of showing a banner.
    var activeTitle: Int?
    /// Adding a source from a signed-out card in Home or Library. Presented by `MainView`, which stays when the first
    /// source signs the app in and the card goes away (a sheet on the card would be torn down mid-save).
    var addSource: AddSourceSheet?
    /// The Files folder picker, from the same cards (see `addSource`).
    var addingFolder = false
    /// Auto-clean's first list, asking before it deletes (`MainView`'s sheet).
    var cleanupReview: [LibraryEntry]?

    /// One of `MainView`'s sheets or full-screen pages is up, or about to be (set this update, not yet presented).
    var presentsSomething: Bool {
        versions != nil || seasonQuestion != nil || fixMatch != nil || ratingPrompt != nil || showSettings || showSurprise
            || showBlast || showProfiles || addSource != nil || addingFolder || cleanupReview != nil
    }

    func open(_ item: CatalogItem) { push(.title(item)) }

    /// The title's page, unless it's already the page on screen (e.g. the player was started from it).
    func showTitle(_ item: CatalogItem) {
        if case let .title(current)? = path(of: tab).last, current.tmdbID == item.tmdbID, current.mediaType == item.mediaType { return }
        push(.title(item))
    }

    /// Nothing is pushed over `tab`'s first page.
    func isAtRoot(_ tab: AppTab) -> Bool { path(of: tab).isEmpty }

    private func path(of tab: AppTab) -> [Route] {
        switch tab {
        case .home: homePath
        case .movies: moviesPath
        case .tv: tvPath
        case .search: searchPath
        case .upcoming: upcomingPath
        case .library: libraryPath
        }
    }
    func open(_ chart: IMDbChart) { push(.chart(chart)) }
    func openPerson(_ id: Int) { push(.person(id)) }
    func openCollection(_ id: Int) { push(.collection(id)) }
    func openMyList() { push(.myList) }
    /// The Downloads page's group to scroll to when it opens (a Library card's show).
    var downloadsFocus: String?

    func openDownloads(focus: String? = nil) {
        downloadsFocus = focus
        push(.downloads)
    }
    func openFiles() { push(.files(.root)) }
    func openFolder(_ folder: FilesFolder) { push(.files(folder)) }
    func openTrash() { push(.trash) }
    func openLists(_ kind: MediaKind) { push(.mdbLists(kind)) }
    func openChart(_ chart: MDBListChart, _ kind: MediaKind) { push(.mdbChart(chart, kind)) }
    func openList(_ list: MDBList) { push(.mdbList(list)) }
    func openIMDbWatchlist() { push(.imdbWatchlist) }

    private func push(_ route: Route) {
        switch tab {
        case .home: homePath.append(route)
        case .movies: moviesPath.append(route)
        case .tv: tvPath.append(route)
        case .search: searchPath.append(route)
        case .upcoming: upcomingPath.append(route)
        case .library: libraryPath.append(route)
        }
    }

    /// Back one page in the current tab (Esc / ⌘[ on a keyboard). False when already at the tab's first page.
    @discardableResult
    func goBack() -> Bool {
        switch tab {
        case .home: homePath.popLast() != nil
        case .movies: moviesPath.popLast() != nil
        case .tv: tvPath.popLast() != nil
        case .search: searchPath.popLast() != nil
        case .upcoming: upcomingPath.popLast() != nil
        case .library: libraryPath.popLast() != nil
        }
    }

    func popToRoot(_ tab: AppTab) {
        switch tab {
        case .home: homePath = []
        case .movies: moviesPath = []
        case .tv: tvPath = []
        case .search: searchPath = []
        case .upcoming: upcomingPath = []
        case .library: libraryPath = []
        }
    }

    func play(_ entry: LibraryEntry, resumeFrom: Int, next: NextEpisode? = nil, source: PlaybackSource = .automatic,
              exactStart: Bool = false) {
        let played = entry.match.map { PlayedTitle(tmdbID: $0.tmdbID, kind: $0.mediaType, title: $0.title) }
        player = PlayerRequest(entry: entry, title: entry.displayTitle, resumeFrom: resumeFrom, played: played, next: next,
                               season: entry.match?.season, episode: entry.match?.episode, source: source, exactStart: exactStart)
    }

    /// An Up Next card: plays the episode from the start, or opens the show on it when it isn't in put.io.
    func open(_ card: UpNextCard) {
        if let entry = card.entry {
            play(entry, resumeFrom: 0, exactStart: true)
        } else {
            push(.episode(card.titleItem, EpisodeKey(tmdbID: card.tmdbID, season: card.season, episode: card.episode)))
        }
    }

    func play(_ transfer: TrackedTransfer) {
        guard let file = transfer.playableFile else { return }
        let pending = transfer.pending
        let played = pending.tmdbID > 0 ? PlayedTitle(tmdbID: pending.tmdbID, kind: pending.kind, title: pending.title) : nil
        player = PlayerRequest(entry: LibraryEntry(file: file, match: nil, folderName: nil), title: pending.title,
                               resumeFrom: 0, played: played, next: nil, season: pending.season, episode: pending.episode)
    }
}
