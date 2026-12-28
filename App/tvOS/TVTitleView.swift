import AMDBCore
import AMDBKit
import SwiftUI

/// A movie or show: full-screen art; logo, details, scores and actions at the bottom left; then episodes,
/// cast & crew (round photos → person pages), the collection, and more like this.
struct TVTitleView: View {
    let item: CatalogItem
    @Environment(AppModel.self) private var app
    @Environment(TVRouter.self) private var router
    @State private var model: TitleModel?

    var body: some View {
        // A Kids profile opens the page only once the title's rating is known and fits the child's age (an episode
        // goes by its show's). Nothing of the title shows before that: no artwork, no name.
        switch app.kidsAccess(TitleRef(item)) {
        case .hidden:
            TVKidsUnavailablePage().toolbar(.hidden, for: .tabBar)
        case .checking:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).tvPageBackground().toolbar(.hidden, for: .tabBar)
        case .allowed:
            page
        }
    }

    private var page: some View {
        ZStack {
            TVBackdrop(path: model?.detail?.item.backdropPath ?? item.backdropPath ?? item.posterPath, seed: item.title)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    // Shows: the header takes a little over half the screen so the seasons and episodes are in view.
                    header.containerRelativeFrame(.vertical, alignment: .bottomLeading) { height, _ in
                        item.mediaType == .tv ? height * 0.6 : height
                    }
                    VStack(alignment: .leading, spacing: 30) {
                        if item.mediaType == .tv, let model { TVEpisodes(model: model, item: item) }
                        castAndCrew
                        let recommendations = app.kidsVisible(model?.detail?.recommendations ?? [])
                        if !recommendations.isEmpty {
                            TVCatalogShelf(row: CatalogRow(id: "more", title: "More Like This", items: recommendations))
                        }
                    }
                    .padding(.top, 30)
                    .padding(.bottom, 90)
                    .background {
                        // Fades up into the art so there's no hard edge under the header.
                        Color.black.overlay(alignment: .top) {
                            LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)
                                .frame(height: 220).offset(y: -220)
                        }
                        .ignoresSafeArea(edges: .horizontal)
                    }
                }
            }
            .scrollClipDisabled()
        }
        .toolbar(.hidden, for: .tabBar)
        .task {
            guard model == nil, let catalog = app.catalog else { return }
            let title = TitleModel(item: item, catalog: catalog, library: app.library, transfers: app.transfers,
                                   ratings: { [app] imdbID, tmdbID, kind in await app.ratings(imdbID: imdbID, tmdbID: tmdbID, kind: kind) },
                                   episodeRatings: { [app] imdbID, season in await app.episodeRatings(seriesIMDbID: imdbID, season: season) })
            model = title
            await title.load()
            // What the page learned of the rating keeps the Kids gate up to date.
            if let detail = title.detail, let ref = TitleRef(item) { app.certifications.note(detail.ageRating, for: ref) }
        }
    }

    /// After the kind, genre, year and running time: "In your library", and "Your rating 8/10" once this profile has
    /// rated the movie (shows aren't rated as a whole; nothing shows for a title watched and not rated).
    private var metaExtras: [String] {
        var extras = app.library.matching(tmdbID: item.tmdbID).isEmpty ? [] : ["In your library"]
        if let key = TitleMarks.key(tmdbID: item.tmdbID, kind: item.mediaType, season: nil, episode: nil),
           let mine = app.rating(for: key) {
            extras.append("Your rating \(mine)/10")
        }
        return extras
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 22) {
            TVTitleArt(item: item, logoPath: model?.detail?.logoPath)
            TVMetaLine(item: item, detail: model?.detail, extra: metaExtras, ageRating: model?.detail?.ageRating, showsAgeRating: true)
            TVRatingsLine(ratings: model?.ratings, tmdb: model?.detail?.item.voteAverage ?? item.voteAverage)
            let overview = model?.detail?.item.overview.isEmpty == false ? model!.detail!.item.overview : item.overview
            if !overview.isEmpty {
                Text(overview).font(.system(size: 26)).foregroundStyle(.white.opacity(0.86)).lineLimit(3)
                    .frame(maxWidth: 940, alignment: .leading)
            }
            if let model { TVTitleActions(model: model, item: item).padding(.top, 14) }
            if let model, model.error != nil {
                HStack(spacing: 24) {
                    Text("Couldn't load details.").font(.system(size: 24)).foregroundStyle(TVMetrics.secondaryText)
                    Button("Try Again") { Task { await model.load() } }.tvPill()
                }
            }
            if let collection = model?.detail?.collection {
                Button { router.open(.collection(collection.id)) } label: {
                    Label("Part of the \(collection.name) · Watch in order", systemImage: "square.stack")
                }
                .tvPill()
            }
        }
        .padding(.horizontal, TVMetrics.edge)
        .padding(.bottom, 80)
        .focusSection()
    }

    @ViewBuilder private var castAndCrew: some View {
        let cast = model?.detail?.cast ?? []
        let crew = (model?.detail?.crew ?? []).prefix(2)
        if !cast.isEmpty || !crew.isEmpty {
            TVShelf(title: "Cast & Crew") {
                ForEach(Array(cast.prefix(14).enumerated()), id: \.offset) { _, member in
                    TVCastCircle(member: member) { if let id = member.id { router.open(.person(id)) } }
                }
                ForEach(Array(crew.enumerated()), id: \.offset) { _, member in
                    TVCastCircle(member: member, role: member.character ?? "Director") { if let id = member.id { router.open(.person(id)) } }
                }
            }
        }
    }
}

/// Play / Resume / Get & Watch / progress, then Versions, My List and Trailer — shared by title pages and Home's hero.
/// A title in more than one source can be played from a specific one; without put.io, Get & Watch can't be offered.
struct TVTitleActions: View {
    let model: TitleModel
    let item: CatalogItem
    var showsDetails = false
    /// Right after the main button (Play, Resume, Get & Watch…): Surprise Me's Shuffle and Seen it.
    var afterPrimary: AnyView?
    @Environment(AppModel.self) private var app
    @Environment(TVRouter.self) private var router
    @State private var working = false
    @State private var message: String?
    @State private var trailer: TrailerURL?
    @State private var seasonQuestion: SeasonQuestion?
    /// The main button (Play / Resume / Get & Watch) takes focus first, as in Apple's TV app.
    @FocusState private var primaryFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 22) {
                if item.mediaType == .movie {
                    primary
                } else {
                    showPrimary
                    if showsDetails {
                        Button { router.open(item) } label: { Label("Episodes", systemImage: "list.bullet") }.tvPill()
                            .focused($primaryFocused)
                        // Nothing to play or get: Episodes is the main button.
                        if !showHasPrimary { afterMain }
                    }
                }
                TVMyListCircle(item: item)
                if let imdbID = model.detail?.imdbID {
                    Button { Task { await playTrailer(imdbID) } } label: { Image(systemName: "film") }
                        .tvCircle().accessibilityLabel("Trailer")
                }
                if showsDetails {
                    Button { router.open(item) } label: { Image(systemName: "ellipsis") }
                        .tvCircle().accessibilityLabel("More info")
                } else if model.detail != nil {
                    TVTitleMoreButton(item: item)
                }
            }
            if let message { Text(message).font(.system(size: 22)).foregroundStyle(TVMetrics.secondaryText) }
        }
        .defaultFocus($primaryFocused, true)
        .fullScreenCover(item: $trailer) { TVTrailerPlayer(url: $0.url).ignoresSafeArea() }
        .seasonQuestion($seasonQuestion) { asked, note in
            openVersions(season: asked.target.season, episode: asked.target.episode, note: note)
        }
    }

    /// Shows: resume where you left off, or play the episode up next after a watched one (get it when it isn't in
    /// the library), else the first episode you have.
    @ViewBuilder private var showPrimary: some View {
        let card = app.library.watchingCard(tmdbID: item.tmdbID)
        if let entry = card?.resumeEntry {
            let seconds = app.library.resumeSeconds(for: entry)
            Button { router.play(entry, from: seconds) } label: {
                Label("Resume \(Self.episodeLabel(entry))", systemImage: "play.fill")
            }
            .tvPill().focused($primaryFocused)
            afterMain
            TVPlayFromButton(choices: model.playChoices(season: entry.match?.season, episode: entry.match?.episode), current: entry)
        } else if let next = card?.upNext {
            if let entry = next.entry {
                Button { router.play(entry, from: 0, exactStart: true) } label: {
                    Label("Play \(next.episodeLabel)", systemImage: "play.fill")
                }
                .tvPill().focused($primaryFocused)
                afterMain
                TVPlayFromButton(choices: model.playChoices(season: entry.match?.season, episode: entry.match?.episode), current: entry)
            } else if case let .downloading(transfer) = model.action(season: next.season, episode: next.episode) {
                TVTransferStatus(transfer: transfer)
                afterMain
            } else if !app.canGet {
                // Getting it needs put.io and its search-sources.json: just say what's next.
                Text(next.label).font(.system(size: 24, weight: .semibold)).foregroundStyle(TVMetrics.secondaryText)
                afterMain
            } else {
                Button { Task { await get(season: next.season, episode: next.episode) } } label: {
                    if working { Label("Matching…", systemImage: "hourglass") } else {
                        Label("Get \(next.episodeLabel)", systemImage: "icloud.and.arrow.down")
                    }
                }
                .tvPill().disabled(working).focused($primaryFocused)
                afterMain
                getSeasonButton(next.season)
            }
        } else if let first = app.library.matching(tmdbID: item.tmdbID).min(by: Self.episodeOrder) {
            Button { router.play(first, from: 0) } label: { Label("Play \(Self.episodeLabel(first))", systemImage: "play.fill") }
                .tvPill().focused($primaryFocused)
            afterMain
        } else if !showsDetails, !app.canGet {
            // Nothing to get episodes with: say so (or offer sign-in) where Play would be.
            notInLibrary
            afterMain
        }
    }

    /// `showPrimary` shows a main button (or what stands for one); otherwise `afterPrimary` follows Episodes.
    private var showHasPrimary: Bool {
        let card = app.library.watchingCard(tmdbID: item.tmdbID)
        return card?.resumeEntry != nil || card?.upNext != nil || !app.library.matching(tmdbID: item.tmdbID).isEmpty
            || (!showsDetails && !app.canGet)
    }

    @ViewBuilder private var afterMain: some View {
        if let afterPrimary { afterPrimary }
    }

    /// Beside "Get S1 E2": the whole season as one download (Versions, to pick the pack). Not on Home's hero, not
    /// while that season is already downloading as a pack, and not once every episode of it is in put.io.
    @ViewBuilder private func getSeasonButton(_ season: Int) -> some View {
        if !showsDetails, app.transfers.season(tmdbID: item.tmdbID, season: season) == nil,
           model.seasonMark(season) != .inPutio {
            Button { openVersions(season: season) } label: {
                Label("Get Season \(season)", systemImage: "square.stack.3d.down.right")
            }
            .tvPill()
            .accessibilityIdentifier("get-season")
        }
    }

    static func episodeLabel(_ entry: LibraryEntry) -> String {
        guard let season = entry.match?.season else { return "" }
        return "S\(season)" + (entry.match?.episode.map { " E\($0)" } ?? "")
    }

    static func episodeOrder(_ a: LibraryEntry, _ b: LibraryEntry) -> Bool {
        (a.match?.season ?? 0, a.match?.episode ?? 0) < (b.match?.season ?? 0, b.match?.episode ?? 0)
    }

    @ViewBuilder private var primary: some View {
        switch model.action() {
        case .get where !app.canGet:
            // Without Get (no put.io, or no search-sources.json in it): the featured slider opens the title's page;
            // the page says so.
            if showsDetails {
                Button { router.open(item) } label: { Label("More Info", systemImage: "info.circle") }
                    .tvPill().focused($primaryFocused)
            } else {
                notInLibrary
            }
            afterMain
        case .get:
            Button { Task { await get() } } label: {
                if working { Label("Matching…", systemImage: "hourglass") } else { Label("Get & Watch", systemImage: "play.fill") }
            }
            .tvPill().disabled(working).focused($primaryFocused)
            afterMain
            Button { openVersions() } label: { Label("Versions", systemImage: "square.stack.3d.up") }.tvPill()
        case let .play(entry):
            Button { router.play(entry, from: 0) } label: { Label("Play", systemImage: "play.fill") }.tvPill().focused($primaryFocused)
            afterMain
            TVPlayFromButton(choices: model.playChoices(), current: entry)
            if app.canGet {
                Button { openVersions() } label: { Label("Versions", systemImage: "square.stack.3d.up") }.tvPill()
            }
        case let .resume(entry, seconds):
            Button { router.play(entry, from: seconds) } label: { Label("Resume \(Format.clock(seconds))", systemImage: "play.fill") }.tvPill()
                .focused($primaryFocused)
            afterMain
            Button { router.play(entry, from: 0, exactStart: true) } label: { Image(systemName: "arrow.counterclockwise") }
                .tvCircle().accessibilityLabel("Start over")
            TVPlayFromButton(choices: model.playChoices(), current: entry)
            // Partly watched: another copy (4K instead of 1080p…) goes on from here.
            if app.canGet {
                Button { openVersions() } label: { Label("Versions", systemImage: "square.stack.3d.up") }.tvPill()
            }
        case let .downloading(transfer):
            TVTransferStatus(transfer: transfer)
            afterMain
            // Downloads are the account's: a Kids profile doesn't cancel them.
            if !app.isKidsActive {
                Button("Cancel") { Task { try? await app.transfers.cancel(transfer.id) } }.tvPill()
            }
        case let .failed(transfer):
            // A Kids profile never gets anything (so never another version or more room for one).
            if !app.isKidsActive {
                let another = Button {
                    app.transfers.dismiss(transfer.id)
                    openVersions()
                } label: { Label("Try Another Version", systemImage: "arrow.triangle.2.circlepath") }.tvPill()
                if transfer.canRetry {
                    TVRetryDownloadButton(transfer: transfer).tvPill().focused($primaryFocused)
                    another
                } else {
                    another.focused($primaryFocused)
                }
            } else {
                TVNotInLibraryNote()
            }
            afterMain
        }
    }

    /// Without put.io: signed out, a way to sign in; signed in to other sources, says plainly the title isn't in the library.
    @ViewBuilder private var notInLibrary: some View {
        if app.isSignedIn {
            TVNotInLibraryNote()
        } else {
            Button { router.showSignIn = true } label: { Label("Sign In to Play", systemImage: "person.crop.circle.badge.checkmark") }
                .tvPill().focused($primaryFocused)
                .accessibilityIdentifier("sign-in-to-play")
        }
    }

    /// The movie, or one episode (a show's Up Next).
    private func get(season: Int? = nil, episode: Int? = nil) async {
        // Getting sends to put.io: without it, sign in first.
        guard app.canGet else {
            if app.putio == nil { router.showSignIn = true }
            return
        }
        guard let query = model.query(season: season, episode: episode) else {
            message = model.queryUnavailableMessage
            return
        }
        guard app.settings.oneTapGet else { return openVersions(season: season, episode: episode) }
        working = true
        defer { working = false }
        let target = model.target(season: season, episode: episode)
        switch await app.smartGet(query, target: target, seasonEpisodes: model.episodeCount(season: season)) {
        case .sent: message = "Sent to put.io. It'll play here as soon as it's ready."
        case let .noMatch(reason): openVersions(season: season, episode: episode, note: reason.message)
        case let .seasonOffer(offer): seasonQuestion = SeasonQuestion(offer: offer, query: query, target: target)
        case .failed where app.transfers.room.presentRefusal(for: target):
            message = "Not enough space on put.io."
        case let .failed(error):
            openVersions(season: season, episode: episode, note: error.getMessage)
        case let .already(already): message = already.userMessage
        }
    }

    private func openVersions(season: Int? = nil, episode: Int? = nil, note: String? = nil) {
        guard let query = model.query(season: season, episode: episode) else {
            message = model.queryUnavailableMessage
            return
        }
        router.open(.versions(TVVersionsRequest(query: query, target: model.target(season: season, episode: episode),
                                                playNow: app.library.matching(tmdbID: item.tmdbID, season: season, episode: episode),
                                                note: note)))
    }

    private func playTrailer(_ imdbID: String) async {
        if let video = await app.trailer(imdbID: imdbID) { trailer = TrailerURL(url: video.url) } else { message = "No trailer found." }
    }
}

/// When more than one source has the title: play it from a specific one (Play itself uses the one played last).
struct TVPlayFromButton: View {
    let choices: [TitleModel.PlayChoice]
    let current: LibraryEntry
    @Environment(AppModel.self) private var app
    @Environment(TVRouter.self) private var router
    @State private var asking = false

    var body: some View {
        if choices.count > 1 {
            Button { asking = true } label: { Image(systemName: "chevron.down") }
                .tvCircle()
                .accessibilityLabel("Play from another library")
                .accessibilityIdentifier("play-from-menu")
                .confirmationDialog("Play from", isPresented: $asking, titleVisibility: .visible) {
                    ForEach(choices, id: \.entry.id) { choice in
                        Button((choice.entry.id == current.id ? "✓ " : "") + "Play from \(choice.sourceName)") {
                            router.play(choice.entry, from: app.library.resumeSeconds(for: choice.entry))
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                }
        }
    }
}

/// The title page's ⋯: Mark as Watched / Unwatched for the movie, or the whole show (both while it's partly
/// watched). Guest keeps no marks: hidden.
struct TVTitleMoreButton: View {
    let item: CatalogItem
    @Environment(AppModel.self) private var app
    @State private var asking = false

    var body: some View {
        // A whole show being marked (TMDB lists its episodes first): a spinner till it's done.
        Button { asking = true } label: {
            if app.markingTitles.contains(item.tmdbID) { ProgressView() } else { Image(systemName: "ellipsis") }
        }
            .tvCircle()
            .accessibilityLabel("More")
            .accessibilityValue(app.markingTitles.contains(item.tmdbID) ? "Marking" : "")
            .accessibilityIdentifier("title-more")
            .confirmationDialog(item.title, isPresented: $asking, titleVisibility: .visible) {
                MarkWatchedItems(title: item, app: app)
                Button("Cancel", role: .cancel) {}
            }
            .hiddenForGuest()
    }
}

/// Said plainly where Play would be, for a title that isn't in the user's library.
struct TVNotInLibraryNote: View {
    var body: some View {
        Label("Not in your library", systemImage: "icloud.slash")
            .font(.system(size: 27, weight: .semibold))
            .labelStyle(TVActionLabelStyle())
            .foregroundStyle(.white.opacity(0.8))
            .padding(.horizontal, 38).frame(height: 76)
            .background(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 1))
            .fixedSize()
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("not-in-library")
    }
}

/// ＋ / ✓ My List as a round button.
struct TVMyListCircle: View {
    let item: CatalogItem
    @Environment(AppModel.self) private var app

    var body: some View {
        let saved = app.myList.contains(item)
        Button { Task { await app.myList.toggle(item) } } label: { Image(systemName: saved ? "checkmark" : "plus") }
            .tvCircle()
            .accessibilityLabel(saved ? "Remove from My List" : "Add to My List")
            // Guest keeps no list.
            .hiddenForGuest()
    }
}

/// Seasons and episodes: IMDb score per episode, best of season, resume points; choose to play, get or pick a version.
/// Without put.io, episodes that aren't in the library say so.
struct TVEpisodes: View {
    let model: TitleModel
    let item: CatalogItem
    @Environment(AppModel.self) private var app
    @Environment(TVRouter.self) private var router
    @State private var message: String?
    /// Episodes being looked up (Get & Watch) before put.io starts downloading them.
    @State private var searching: Set<Int> = []
    @State private var deleting: [LibraryEntry] = []
    @State private var seasonQuestion: SeasonQuestion?
    /// Select on the season already chosen: offers the whole season.
    @State private var seasonOffer: Int?
    @FocusState private var focusedSeason: Int?

    var body: some View {
        let seasons = model.detail?.seasons ?? []
        VStack(alignment: .leading, spacing: 6) {
            if !seasons.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        ForEach(seasons, id: \.number) { season in
                            // The first Select shows the season; Select again on it (or holding Select on any
                            // season) offers to get all of it.
                            Button {
                                if model.selectedSeason == season.number, canGetSeason(season.number) {
                                    seasonOffer = season.number
                                } else {
                                    Task { await model.selectSeason(season.number) }
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Text(season.name)
                                    // Downloading: the clock. Every episode watched: the tick. Being in put.io needs
                                    // no mark (a tick reads as watched on a TV).
                                    if case let .downloading(text)? = model.seasonMark(season.number) {
                                        DownloadMark(status: .downloading(text), size: 20)
                                    } else if model.isSeasonWatched(season.number) {
                                        TVWatchedMark(size: 20)
                                    }
                                }
                            }
                            .tvChip(selected: model.selectedSeason == season.number)
                            .focused($focusedSeason, equals: season.number)
                            .contextMenu {
                                if canGetSeason(season.number) {
                                    Button("Get Season \(season.number)", systemImage: "square.stack.3d.down.right") {
                                        openVersions(season.number, nil)
                                    }
                                }
                                MarkWatchedItems(season: season.number, of: model, app: app)
                            }
                            .accessibilityIdentifier("season-\(season.number)")
                        }
                    }
                    .padding(.horizontal, TVMetrics.edge).padding(.vertical, 20)
                }
                .focusSection()
                if let season = focusedSeason, season == model.selectedSeason, canGetSeason(season) {
                    Text("Select again to get all of Season \(season)")
                        .font(.system(size: 22)).foregroundStyle(TVMetrics.secondaryText)
                        .padding(.horizontal, TVMetrics.edge)
                }
            }
            if let message { Text(message).font(.system(size: 22)).foregroundStyle(TVMetrics.secondaryText).padding(.horizontal, TVMetrics.edge) }
            if let season = model.selectedSeason, let pack = app.transfers.season(tmdbID: item.tmdbID, season: season) {
                HStack(spacing: 12) {
                    DownloadMark(status: .downloading(nil), size: 22)
                    Text("Getting Season \(season) · \(pack.statusText)").monospacedDigit()
                }
                .font(.system(size: 22, weight: .semibold))
                .padding(.horizontal, TVMetrics.edge)
                .accessibilityElement(children: .combine)
            }
            if let season = model.selectedSeason {
                TVShelf(title: "Episodes", trailing: AnyView(Text("Hold Select for more").font(.system(size: 20)).foregroundStyle(TVMetrics.secondaryText))) {
                    ForEach(model.episodes) { episode in
                        let entries = app.library.matching(tmdbID: item.tmdbID, season: season, episode: episode.number)
                        let action = model.action(season: season, episode: episode.number)
                        // The same position the action resumes (another copy may have been watched last).
                        let resume: Int = switch action {
                        case let .resume(_, seconds): seconds
                        default: entries.map { app.library.resumeSeconds(forTitleOf: $0) }.max() ?? 0
                        }
                        // Watched to the end (and not started again): "Watched" and a full bar. A position in the
                        // credits counts too (put.io's, from another device). No file of it left: seen if it was.
                        let finished = entries.contains { app.library.isWatched($0) && (resume < 30 || app.library.resumeSeconds(for: $0) == resume) }
                            || (entries.isEmpty && app.library.hasWatchedMark(tmdbID: item.tmdbID, kind: .tv, season: season,
                                                                              episode: episode.number))
                        TVEpisodeCard(title: "\(episode.number). \(episode.name)",
                                      subtitle: subtitle(episode, season: season, action: action, resume: resume,
                                                         finished: finished),
                                      imagePath: episode.stillPath ?? item.backdropPath,
                                      state: cardState(action, searching: searching.contains(episode.number), finished: finished),
                                      watched: finished ? 1 : episode.runtimeMinutes.map { Double(resume) / Double($0 * 60) }) {
                            tap(action, season: season, episode: episode.number)
                        } menu: {
                            menu(action, season: season, episode: episode.number, entries: entries, watched: finished)
                        }
                    }
                }
            }
        }
        .confirmationDialog("Season \(seasonOffer ?? 0)", isPresented: Binding(get: { seasonOffer != nil }, set: { if !$0 { seasonOffer = nil } }),
                            titleVisibility: .visible, presenting: seasonOffer) { season in
            Button("Get Season \(season)") { openVersions(season, nil) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Every episode as one download. Pick the version next.")
        }
        .seasonQuestion($seasonQuestion) { asked, note in
            if let season = asked.target.season { openVersions(season, asked.target.episode, note: note) }
        }
        // Opened before the library knew where you are: move to the season being watched once it's known.
        .task(id: "\(model.watchingSeason ?? 0)-\(model.detail != nil)") { await model.followWatchingSeason() }
        .alert(deleting.count == 1 ? "Delete this episode from put.io?" : "Delete \(deleting.count) files from put.io?",
               // Never in a Kids profile, even when asked for before the switch.
               isPresented: Binding(get: { !deleting.isEmpty && !app.isKidsActive }, set: { if !$0 { deleting = [] } })) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                let doomed = deleting
                Task {
                    guard !app.isKidsActive else { return }
                    try? await app.library.delete(doomed)
                    await app.storage.refresh()
                }
            }
        } message: {
            Text("It goes to put.io's Trash.")
        }
    }

    private func subtitle(_ episode: Episode, season: Int, action: TitleAction, resume: Int, finished: Bool) -> String {
        var parts: [String] = []
        switch action {
        case .resume: parts.append("Resume \(Format.clock(resume))")
        case .play: parts.append(finished ? "Watched" : "In your library")
        case let .downloading(transfer): parts.append("Getting · \(transfer.statusText)")
        // (A Kids profile can't choose another.)
        case let .failed(transfer):
            parts.append(app.isKidsActive ? "Didn't download" : "Didn't download · " + (transfer.canRetry ? "select to retry" : "choose another version"))
        case .get: if !app.canGet, app.isSignedIn { parts.append("Not in your library") }
        }
        // This profile's own rating of the episode.
        if let key = TitleMarks.key(tmdbID: item.tmdbID, kind: .tv, season: season, episode: episode.number),
           let mine = app.rating(for: key) {
            parts.append("Rated \(mine)")
        }
        if let score = model.episodeRatings[episode.number] { parts.append(String(format: "IMDb %.1f", score.rating)) }
        if let runtime = Format.runtime(episode.runtimeMinutes) { parts.append(runtime) }
        if isBest(episode.number) { parts.append("Best of season") }
        return parts.joined(separator: " · ")
    }

    private func isBest(_ number: Int) -> Bool {
        let scores = model.episodeRatings
        guard scores.count >= 3, let mine = scores[number]?.rating else { return false }
        return scores.values.allSatisfy { $0.rating <= mine } && scores.values.filter { $0.rating == mine }.count == 1
    }

    private func cardState(_ action: TitleAction, searching: Bool, finished: Bool) -> TVEpisodeState {
        if searching { return .searching }
        switch action {
        case .play, .resume: return finished ? .watched : .ready
        case let .downloading(transfer): return .downloading(Double(transfer.percent) / 100, transfer.statusText)
        case .failed: return .failed
        case .get: return .notInPutio
        }
    }

    /// The whole season can be got: Get is on (never in a Kids profile), it isn't already downloading as one, and
    /// not every episode of it is in put.io already.
    private func canGetSeason(_ season: Int) -> Bool {
        app.canGet && app.transfers.season(tmdbID: item.tmdbID, season: season) == nil && model.seasonMark(season) != .inPutio
    }

    /// Select: plays what's in the library; gets what isn't (progress shows on the card, then select plays it).
    /// Without put.io: signed out, it offers sign-in; otherwise says the episode isn't in the library.
    private func tap(_ action: TitleAction, season: Int, episode: Int) {
        switch action {
        case let .play(entry): router.play(entry, from: 0)
        case let .resume(entry, seconds): router.play(entry, from: seconds)
        case .downloading: message = "Still downloading to put.io. It plays as soon as it's ready."
        // A Kids profile never gets anything: nothing to do.
        case let .failed(transfer):
            guard !app.isKidsActive else { return }
            if transfer.canRetry { Task { await router.retryDownloads([transfer.id], app: app) } } else { openVersions(season, episode) }
        case .get where !app.canGet:
            if app.isSignedIn { message = "Episode \(episode) isn't in your library." } else { router.showSignIn = true }
        case .get:
            if app.settings.oneTapGet { Task { await get(season, episode) } } else { openVersions(season, episode) }
        }
    }

    /// Hold Select: everything else for the episode.
    @ViewBuilder private func menu(_ action: TitleAction, season: Int, episode: Int, entries: [LibraryEntry],
                                   watched: Bool) -> some View {
        switch action {
        case let .play(entry):
            Button("Play") { router.play(entry, from: 0) }
        case let .resume(entry, seconds):
            Button("Resume \(Format.clock(seconds))") { router.play(entry, from: seconds) }
            Button("Start Over") { router.play(entry, from: 0, exactStart: true) }
        case let .downloading(transfer):
            if !app.isKidsActive {
                Button("Cancel Download", role: .destructive) { Task { try? await app.transfers.cancel(transfer.id) } }
            }
        case let .failed(transfer):
            if transfer.canRetry, !app.isKidsActive {
                Button("Retry") { Task { await router.retryDownloads([transfer.id], app: app) } }
            }
        case .get:
            if app.canGet { Button("Get & Watch") { Task { await get(season, episode) } } }
        }
        // More than one source has it: play it from a specific one.
        let choices = model.playChoices(season: season, episode: episode)
        if choices.count > 1 {
            ForEach(choices, id: \.entry.id) { choice in
                Button("Play from \(choice.sourceName)") { router.play(choice.entry, from: app.library.resumeSeconds(for: choice.entry)) }
            }
        }
        MarkWatchedItems(episode: EpisodeKey(tmdbID: item.tmdbID, season: season, episode: episode), watched: watched, app: app)
        if app.canGet {
            Button(entries.isEmpty ? "Choose Version" : "Other Versions") { openVersions(season, episode) }
            Button("Get Whole Season") { openVersions(season, nil) }
        }
        // Only put.io's files can be deleted from here, and never from a Kids profile (deleting is the parent's).
        let putio = entries.filter(\.isPutio)
        if !putio.isEmpty, !app.isKidsActive {
            Button(putio.count == 1 ? "Delete from put.io" : "Delete \(putio.count) Versions from put.io", role: .destructive) {
                deleting = putio
            }
        }
    }

    private func get(_ season: Int, _ episode: Int) async {
        guard !searching.contains(episode) else { return }
        guard let query = model.query(season: season, episode: episode) else {
            message = model.queryUnavailableMessage
            return
        }
        searching.insert(episode)
        defer { searching.remove(episode) }
        message = nil
        let target = model.target(season: season, episode: episode)
        switch await app.smartGet(query, target: target, seasonEpisodes: model.episodeCount(season: season)) {
        case .sent: break
        case let .noMatch(reason): openVersions(season, episode, note: reason.message)
        case let .seasonOffer(offer): seasonQuestion = SeasonQuestion(offer: offer, query: query, target: target)
        case .failed where app.transfers.room.presentRefusal(for: target): break
        case let .failed(error): openVersions(season, episode, note: error.getMessage)
        case let .already(already): message = already.userMessage
        }
    }

    private func openVersions(_ season: Int, _ episode: Int?, note: String? = nil) {
        guard let query = model.query(season: season, episode: episode) else {
            message = model.queryUnavailableMessage
            return
        }
        router.open(.versions(TVVersionsRequest(query: query, target: model.target(season: season, episode: episode),
                                                playNow: app.library.matching(tmdbID: item.tmdbID, season: season, episode: episode),
                                                note: note)))
    }
}

/// An episode: its still with what state it's in (a cloud when it isn't in the library, a ring while it downloads
/// to put.io, a bar for how much was watched, a white tick once it's watched); select does the obvious thing, hold
/// Select shows the rest.
enum TVEpisodeState: Equatable {
    case notInPutio, searching, downloading(Double, String), ready, watched, failed
}

struct TVEpisodeCard<Menu: View>: View {
    let title: String
    let subtitle: String
    let imagePath: String?
    let state: TVEpisodeState
    /// Fraction watched, for the bar along the bottom.
    let watched: Double?
    let action: () -> Void
    @ViewBuilder let menu: () -> Menu

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: action) {
                RemoteImage(path: imagePath, size: "w780", seed: title)
                    .frame(width: TVMetrics.wide.width, height: TVMetrics.wide.height)
                    .overlay { overlay }
                    .overlay(alignment: .bottom) {
                        if let watched, watched > 0.02, state == .ready {
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.3))
                                Capsule().fill(.white).frame(width: (TVMetrics.wide.width - 40) * min(watched, 1))
                            }
                            .frame(height: 6)
                            .padding(.horizontal, 20).padding(.bottom, 16)
                        }
                    }
            }
            .buttonStyle(.card)
            .contextMenu { menu() }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 23, weight: .semibold)).lineLimit(1)
                Text(subtitle).font(.system(size: 20)).foregroundStyle(TVMetrics.secondaryText).lineLimit(1)
            }
            .frame(width: TVMetrics.wide.width, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var overlay: some View {
        switch state {
        case .searching:
            ZStack {
                Color.black.opacity(0.55)
                ProgressView().scaleEffect(1.4)
            }
        case let .downloading(progress, text):
            ZStack {
                Color.black.opacity(0.55)
                ProgressRing(progress: progress, lineWidth: 8)
                    .frame(width: 96, height: 96)
                    .overlay { Text("\(Int(progress * 100))%").font(.system(size: 26, weight: .bold).monospacedDigit()) }
                DownloadMark(status: .downloading(text), size: 22)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.black.opacity(0.55), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(14)
            }
        case .ready:
            // In the library: no mark (only what isn't, or is downloading, has one).
            EmptyView()
        case .watched:
            TVWatchedMark(size: 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(14)
        case .failed:
            DownloadMark(status: .failed, size: 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(14)
        case .notInPutio:
            Image(systemName: "icloud.and.arrow.down")
                .font(.system(size: 26, weight: .semibold))
                .padding(10)
                .background(.black.opacity(0.45), in: Circle())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(14)
        }
    }
}

/// Watched: a white tick (put.io's green check would read as watched too, so being in put.io has no mark here).
struct TVWatchedMark: View {
    var size: CGFloat = 20

    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(.black, .white)
            .accessibilityLabel("Watched")
    }
}

struct TrailerURL: Identifiable {
    let url: URL
    var id: URL { url }
}

/// Transfer progress for the TV: bar, percentage and speed.
struct TVTransferStatus: View {
    let transfer: TrackedTransfer

    var body: some View {
        HStack(spacing: 18) {
            ProgressView(value: Double(transfer.percent), total: 100).frame(width: 260).tint(.white)
            Text(label).font(.system(size: 24, weight: .medium).monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }

    private var label: String {
        switch transfer.phase {
        case .queued: "Queued"
        case .finishing: "Finishing up"
        case .completed: "Preparing"
        default:
            transfer.isStalled ? "Stalled: no peers"
                : ["\(transfer.percent)%", Format.speed(transfer.transfer?.downSpeed)].compactMap { $0 }.joined(separator: " · ")
        }
    }
}
