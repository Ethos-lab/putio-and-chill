import AMDBCore
import AMDBKit
import SwiftUI

/// "Mark as Watched" / "Mark as Unwatched" (a season's: "Mark Season as Watched" / "Mark Season as Unwatched") in a
/// menu: the one that applies, or both for a season or show that's partly watched (`WatchedState`). Guest keeps no
/// marks: none for it. `mark` does the marking (`AppModel.setWatched`), watched or not.
struct MarkWatchedItems: View {
    let state: WatchedState
    var season = false
    /// TMDB is listing the show's episodes for a mark already chosen: one disabled "Marking…" item instead.
    var busy = false
    let mark: @MainActor (Bool) async -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        if app.isGuest {
            EmptyView()
        } else if busy {
            Button {} label: { Label("Marking…", systemImage: "hourglass") }
                .disabled(true)
        } else {
            if state.offersWatched {
                Button { Task { await mark(true) } } label: {
                    Label(season ? "Mark Season as Watched" : "Mark as Watched", systemImage: "checkmark.circle")
                }
            }
            if state.offersUnwatched {
                Button { Task { await mark(false) } } label: {
                    Label(season ? "Mark Season as Unwatched" : "Mark as Unwatched", systemImage: "arrow.uturn.backward.circle")
                }
            }
        }
    }
}

/// Mark as Watched / Unwatched in the hold menu of a movie or show anywhere (rows, search, lists). Its state is read
/// when the menu opens, not for every poster on screen.
struct MarkTitleItems: View {
    let item: CatalogItem
    @Environment(AppModel.self) private var app

    var body: some View { MarkWatchedItems(title: item, app: app) }
}

/// The same for a file being watched: the movie, or that one episode.
struct MarkEntryItems: View {
    let entry: LibraryEntry
    @Environment(AppModel.self) private var app

    var body: some View {
        if let match = entry.match, match.mediaType == .tv {
            if let season = match.season, let episode = match.episode {
                MarkWatchedItems(episode: EpisodeKey(tmdbID: match.tmdbID, season: season, episode: episode), watched: app.library.isWatched(entry), app: app)
            }
        } else if let item = entry.titleItem {
            MarkWatchedItems(title: item, app: app)
        }
    }
}

extension MarkWatchedItems {
    /// A movie or a whole show (title page and Library menus).
    init(title item: CatalogItem, app: AppModel) {
        let tmdbID = item.tmdbID
        if item.mediaType == .tv {
            self.init(state: app.library.showWatchState(tmdbID: tmdbID), busy: app.markingTitles.contains(tmdbID)) { watched in
                await app.setWatched(watched, .show(tmdbID: tmdbID))
            }
        } else {
            self.init(state: app.library.movieWatchState(tmdbID: tmdbID)) { watched in
                await app.setWatched(watched, .movie(tmdbID: tmdbID))
            }
        }
    }

    /// One episode, watched or not as its row shows it.
    init(episode: EpisodeKey, watched: Bool, app: AppModel) {
        self.init(state: WatchedState(any: watched, all: watched)) { watched in
            await app.setWatched(watched, .episode(episode))
        }
    }

    /// A season of the page's show: its aired episodes as shown (another season's: `AppModel.setWatched` asks TMDB).
    init(season: Int, of model: TitleModel, app: AppModel) {
        let tmdbID = model.item.tmdbID
        let episodes = model.airedEpisodeNumbers(season: season)
        self.init(state: model.seasonWatchState(season), season: true, busy: app.markingTitles.contains(tmdbID)) { watched in
            await app.setWatched(watched, .season(tmdbID: tmdbID, season: season, episodes: watched ? episodes : []))
        }
    }
}
