import AMDBCore
import AMDBKit
import SwiftUI

struct TitleView: View {
    let item: CatalogItem
    /// An episode to open the page on (an Up Next card): its season is shown, scrolled to it.
    var focus: EpisodeKey?
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(AmbientController.self) private var ambient
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.keyNavTab) private var tab
    /// iPhone Duo: the backdrop runs under the status bar's strip on that side too.
    @Environment(\.sideRailEdge) private var railEdge
    @State private var model: TitleModel?
    @State private var scrolledToFocus = false
    /// Between onAppear and onDisappear (a tab switch fires neither: hidden tabs stay mounted).
    @State private var isOnScreen = false

    /// The item as it came in, with what TMDB loaded filling in whatever the link that opened the page didn't carry:
    /// a page opened from a new-episode notification, a widget's Up Next card or Downloads' "Go to Show" arrives
    /// with only its id, and showed no artwork, name or year.
    private var shown: CatalogItem {
        guard let loaded = model?.detail?.item else { return item }
        return item.filled(from: loaded)
    }

    var body: some View {
        // A Kids profile opens the page only once the title's rating is known and fits the child's age (an episode
        // goes by its show's). Nothing of the title shows before that: no artwork, no name, no glow.
        switch app.kidsAccess(TitleRef(item)) {
        case .hidden:
            KidsUnavailableView().modifier(KidsGateChrome())
        case .checking:
            ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity).modifier(KidsGateChrome())
        case .allowed:
            ScrollViewReader { proxy in
                page.onChange(of: model?.episodes.count ?? 0) { _, count in
                    guard let focus, !scrolledToFocus, count > 0, model?.selectedSeason == focus.season else { return }
                    scrolledToFocus = true
                    withAnimation { proxy.scrollTo(focus, anchor: .center) }
                }
            }
        }
    }

    private var page: some View {
        GeometryReader { proxy in
            switch TitleLayout.measure(proxy, railEdge: railEdge) {
            case let .panes(strip):
                panes(strip: strip, proxy: proxy)
                    .overlay(alignment: .topLeading) { BackButton() }
                    .overlay { countdown }
            case let .column(sides, split):
                column(sides: sides, split: split)
                    .overlay(alignment: .topLeading) { BackButton() }
                    .overlay { countdown }
            }
        }
        .ambientBackground()
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            isOnScreen = true
            syncActiveTitle()
            ambient.focus(shown)
        }
        .onDisappear {
            isOnScreen = false
            syncActiveTitle()
        }
        .onChange(of: router.tab) { _, _ in syncActiveTitle() }
        // The page opened with only an id: the glow takes the artwork's colors once TMDB has answered.
        .onChange(of: model?.detail?.item) { _, loaded in
            guard loaded != nil, item.backdropPath == nil, item.posterPath == nil else { return }
            ambient.focus(shown)
        }
        .task {
            guard model == nil, let catalog = app.catalog else { return }
            let title = TitleModel(item: item, catalog: catalog, library: app.library, transfers: app.transfers, focus: focus,
                                   ratings: { [app] imdbID, tmdbID, kind in await app.ratings(imdbID: imdbID, tmdbID: tmdbID, kind: kind) },
                                   episodeRatings: { [app] imdbID, season in await app.episodeRatings(seriesIMDbID: imdbID, season: season) })
            model = title
            await title.load()
            // What the page learned of the rating keeps the Kids gate up to date.
            if let detail = title.detail, let ref = TitleRef(item) { app.certifications.note(detail.ageRating, for: ref) }
        }
    }

    @ViewBuilder private var countdown: some View {
        if let transfer = router.countdown, transfer.pending.tmdbID == item.tmdbID {
            CountdownOverlay(transfer: transfer)
        }
    }

    /// One column: the header, then everything else. `sides`: iPhone Duo's side insets, which the words and rows stay
    /// inside while the backdrop runs under them. `split`: a level fold (the open iPhone Duo held upright): the backdrop
    /// and the logo end above its strip and the rest starts below it, so nothing at rest reads across the fold.
    private func column(sides: EdgeInsets, split: TitleLayout.Split?) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 30) {
                TitleHeader(item: shown, model: model, layout: split.map { .split($0, sides: sides) } ?? .overlay(sides: sides))
                belowHeader(panes: false).safeColumn(sides)
            }
            .padding(.bottom, 120)
        }
        .ignoresSafeArea(edges: sides == EdgeInsets() ? .top : [.top, .horizontal])
    }

    /// What follows the header: the collection, the episodes, cast and crew, more like this.
    private func belowHeader(panes: Bool) -> some View {
        VStack(alignment: .leading, spacing: 30) {
            if let collection = model?.detail?.collection { CollectionCard(collection: collection) }
            if item.mediaType == .tv, let model { EpisodeList(model: model, seasonChips: panes) }
            if let detail = model?.detail, !(detail.cast.isEmpty && detail.crew.isEmpty) {
                CastAndCrewRow(cast: detail.cast, crew: detail.crew)
            }
            if case let recommendations = app.kidsVisible(model?.detail?.recommendations ?? []), !recommendations.isEmpty {
                CatalogRowView(row: CatalogRow(id: "more-\(item.id)", title: "More Like This", items: recommendations))
            }
        }
    }

    /// iPhone Duo open, held wide: the backdrop fills the screen; the leading pane holds the header's words and
    /// buttons, the trailing one what sits below the header in one column (the episodes first), each scrolling on its
    /// own and each ending at the fold's strip (`strip`, in the safe area's space).
    private func panes(strip: CGRect, proxy: GeometryProxy) -> some View {
        let size = proxy.size
        let screen = FoldStrips.screen(size: size, safe: proxy.safeAreaInsets)
        return ZStack(alignment: .topLeading) {
            PaneBackdrop(path: shown.backdropPath, seed: shown.title, crease: (strip.midX - screen.minX) / max(screen.width, 1))
            HStack(spacing: 0) {
                ScrollView(.vertical, showsIndicators: false) {
                    TitleHeader(item: shown, model: model, layout: .pane)
                        // Clear of the back button above; at the bottom of the pane when it's shorter, as in the mockup.
                        .padding(.top, 68)
                        .padding(.bottom, 24)
                        .frame(minHeight: size.height, alignment: .bottomLeading)
                }
                .frame(width: max(strip.minX, 0))
                Color.clear.frame(width: strip.width)
                ScrollView(.vertical, showsIndicators: false) {
                    belowHeader(panes: true)
                        // Exactly the pane's width: nothing in it may widen the column past the pane.
                        .frame(width: max(size.width - strip.maxX, 0), alignment: .leading)
                        .padding(.top, 24)
                        .padding(.bottom, 40)
                }
                .frame(width: max(size.width - strip.maxX, 0))
                // Its shelves (cast, more like this) scroll within the pane, not across the strip or under the rail.
                .clipShape(SidesOnly())
                // The pane is about as wide as an iPhone: its rows, cards and episode list take the iPhone layout.
                // Presentations from it (Versions, Get season, the Season question) are the shell's, with the real
                // size class; the in-pane alert (Remove downloads) is the system's and doesn't read it.
                .environment(\.horizontalSizeClass, .compact)
                .environment(\.narrowPane, true)
            }
        }
    }

    /// A ready transfer counts down on this page only while it's the page in view: in the tab that's showing and
    /// not under another page. Hidden tabs stay mounted, so a tab switch has to be noticed here too, or an unseen
    /// page would count down and start playback.
    private func syncActiveTitle() {
        let active = isOnScreen && (tab == nil || router.tab == tab)
        if active {
            router.activeTitle = item.tmdbID
        } else if router.activeTitle == item.tmdbID {
            router.activeTitle = nil
        }
    }
}

/// What a page a Kids profile doesn't show keeps of the page around it: the background and the way back.
struct KidsGateChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ambientBackground()
            .toolbar(.hidden, for: .navigationBar)
            .overlay(alignment: .topLeading) { BackButton() }
    }
}

private extension CatalogItem {
    /// This item with `loaded`'s values wherever this one has none.
    func filled(from loaded: CatalogItem) -> CatalogItem {
        CatalogItem(tmdbID: tmdbID, mediaType: mediaType,
                    title: title.isEmpty ? loaded.title : title,
                    overview: overview.isEmpty ? loaded.overview : overview,
                    posterPath: posterPath ?? loaded.posterPath,
                    backdropPath: backdropPath ?? loaded.backdropPath,
                    profilePath: profilePath ?? loaded.profilePath,
                    year: year ?? loaded.year,
                    voteAverage: voteAverage ?? loaded.voteAverage,
                    genreIDs: genreIDs.isEmpty ? loaded.genreIDs : genreIDs,
                    knownFor: knownFor)
    }
}

private struct TitleHeader: View {
    let item: CatalogItem
    let model: TitleModel?
    var layout: Layout = .overlay(sides: EdgeInsets())
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(AppModel.self) private var app
    @State private var youtubeFallback: TrailerKey?
    @State private var loadingTrailer = false

    enum Layout {
        /// The words over the backdrop's bottom (as it's always been). `sides`: iPhone Duo's side insets, which the
        /// words stay inside while the backdrop runs under them; none elsewhere.
        case overlay(sides: EdgeInsets)
        /// Above a level fold: the backdrop down to the fold's strip, the words below it.
        case split(TitleLayout.Split, sides: EdgeInsets)
        /// The leading pane: just the words (the backdrop is the page's), the main button across the pane.
        case pane
    }

    var body: some View {
        let regular = sizeClass != .compact
        Group {
            switch layout {
            case let .overlay(sides):
                ZStack(alignment: .bottomLeading) {
                    backdrop(height: regular ? 620 : 460)
                    words(pane: false)
                        .frame(maxWidth: 640, alignment: .leading)
                        .padding(.horizontal, Metrics.gutter(sizeClass))
                        .safeColumn(sides)
                        .padding(.bottom, 24)
                        // The page runs under the status bar: a tall header (two lines of ratings, two rows of buttons)
                        // would otherwise grow up under it and the back button. Shorter ones sit at the backdrop's
                        // bottom as before.
                        .padding(.top, regular ? 100 : 124)
                }
            case let .split(split, sides):
                VStack(alignment: .leading, spacing: split.gap) {
                    // The logo or title on the artwork, ending above the strip; the rest below it.
                    ZStack(alignment: .bottomLeading) {
                        backdrop(height: split.artHeight)
                        title
                            .frame(maxWidth: 640, alignment: .leading)
                            .padding(.horizontal, Metrics.gutter(sizeClass))
                            .safeColumn(sides)
                            .padding(.bottom, 12)
                    }
                    words(pane: false, title: false)
                        .frame(maxWidth: 640, alignment: .leading)
                        .padding(.horizontal, Metrics.gutter(sizeClass))
                        .safeColumn(sides)
                }
            case .pane:
                words(pane: true)
                    .padding(.horizontal, Metrics.gutter(sizeClass))
                    .environment(\.widePills, true)
            }
        }
        // YouTube's page is a web browser: never in a Kids profile.
        .fullScreenCover(item: Binding(get: { app.isKidsActive ? nil : youtubeFallback }, set: { youtubeFallback = $0 })) {
            YouTubeFallback(youtubeKey: $0.key) { youtubeFallback = nil }.ignoresSafeArea()
        }
    }

    /// The logo, or the name when there's none.
    @ViewBuilder private var title: some View { title(pane: false) }

    /// `pane`: in the leading pane's scroll view nothing gives the logo a height, and when the words fill the pane
    /// (large text sizes) it would shrink to a sliver; it takes its full box there, sitting on the meta line.
    @ViewBuilder private func title(pane: Bool) -> some View {
        let regular = sizeClass != .compact
        if let logo = model?.detail?.logoPath, pane {
            RemoteImage(path: logo, size: "w500", seed: item.title, contentMode: .fit, alignment: .bottomLeading)
                .frame(maxWidth: regular ? 420 : 260, idealHeight: regular ? 150 : 90, maxHeight: regular ? 150 : 90,
                       alignment: .bottomLeading)
                .accessibilityLabel(item.title)
        } else if let logo = model?.detail?.logoPath {
            RemoteImage(path: logo, size: "w500", seed: item.title, contentMode: .fit, alignment: .leading)
                .frame(maxWidth: regular ? 420 : 260, maxHeight: regular ? 150 : 90, alignment: .leading)
                .accessibilityLabel(item.title)
        } else {
            Text(item.title.uppercased())
                .font(.system(size: regular ? 54 : 32, weight: .ultraLight)).tracking(regular ? 4 : 2)
                .lineLimit(3).minimumScaleFactor(0.6)
        }
    }

    private func backdrop(height: CGFloat) -> some View {
        let regular = sizeClass != .compact
        return ZStack {
            RemoteImage(path: item.backdropPath, size: "w1280", seed: item.title)
                .frame(height: height)
                .frame(maxWidth: .infinity)
                .clipped()
            LinearGradient(colors: [Theme.background.opacity(regular ? 0.8 : 0.3), .clear], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: Theme.background.opacity(0.85), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.45),
                                     .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
    }

    /// Logo or title, the meta line, the overview, genres and the buttons. `pane`: the main button gets a row of its
    /// own across the pane and My List and Trailer share the next, the bell last (the mockup's leading pane).
    /// `title`: false above a level fold, where the logo or title sits on the artwork instead.
    private func words(pane: Bool, title showsTitle: Bool = true) -> some View {
        let detail = model?.detail
        return VStack(alignment: .leading, spacing: 12) {
            if showsTitle { title(pane: pane) }
            MetaLine(item: item, detail: detail, ratings: model?.ratings, showsYourRating: true, showsAgeRating: true)
            Text(detail?.item.overview.isEmpty == false ? detail!.item.overview : item.overview)
                .font(.callout).foregroundStyle(.white.opacity(0.82)).lineLimit(4)
            if let genres = detail?.genres, !genres.isEmpty {
                Text(genres.joined(separator: " · ")).font(.caption).foregroundStyle(.white.opacity(0.55))
            }
            Group {
                if pane {
                    VStack(alignment: .leading, spacing: 12) {
                        primaryActions
                        // Larger text sizes: My List and Trailer go icon-only (their labels stay for VoiceOver), then
                        // the three stack.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) { secondaryActions(bellLast: true) }
                            HStack(spacing: 10) { secondaryActions(bellLast: true, iconOnly: true) }
                            VStack(alignment: .leading, spacing: 10) { secondaryActions(bellLast: true) }
                        }
                    }
                } else {
                    // On narrow screens a transfer's progress gets its own line instead of squeezing the buttons.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { primaryActions; secondaryActions(bellLast: false) }
                        VStack(alignment: .leading, spacing: 12) {
                            primaryActions
                            HStack(spacing: 10) { secondaryActions(bellLast: false) }
                        }
                    }
                }
            }
            .padding(.top, 6)
            if let model, model.error != nil {
                HStack(spacing: 12) {
                    Text("Couldn't load details.").font(.footnote).foregroundStyle(Theme.poor)
                    Button("Try Again") { Task { await model.load() } }
                        .font(.footnote.weight(.semibold))
                }
            }
        }
    }

    @ViewBuilder private var primaryActions: some View {
        if let model, item.mediaType == .movie {
            PrimaryActions(model: model, season: nil, episode: nil)
        } else if let model, item.mediaType == .tv {
            ShowPrimaryActions(model: model)
        }
    }

    /// `bellLast`: the leading pane's order (My List, Trailer, then the bell). `iconOnly`: My List and Trailer as icons.
    @ViewBuilder private func secondaryActions(bellLast: Bool, iconOnly: Bool = false) -> some View {
        let detail = model?.detail
        if detail != nil { MyListButton(item: item, iconOnly: iconOnly) }
        // Shows: new-episode alerts.
        if !bellLast { bell }
        trailerButton(iconOnly: iconOnly)
        if bellLast { bell }
        if detail != nil { TitleMoreMenu(item: item) }
    }

    @ViewBuilder private var bell: some View {
        if model?.detail != nil, item.mediaType == .tv {
            EpisodeBell(show: item).glassCapsule()
        }
    }

    @ViewBuilder private func trailerButton(iconOnly: Bool) -> some View {
        let detail = model?.detail
        // A Kids profile: IMDb's trailer only (it plays in the app's player); YouTube's fallback is a web page.
        if detail?.imdbID != nil || (detail?.trailerYouTubeKey != nil && !app.isKidsActive) {
            Button { Task { await playTrailer() } } label: {
                if loadingTrailer {
                    ProgressView().controlSize(.small).frame(minWidth: 60).widePill()
                } else if iconOnly {
                    Image(systemName: "play.rectangle.fill").font(.headline).frame(width: 22, height: 22).widePill()
                } else {
                    Label("Trailer", systemImage: "play.rectangle.fill").widePill()
                }
            }
            .buttonStyle(.glassPill)
            .disabled(loadingTrailer)
            .accessibilityLabel("Trailer")
        }
    }

    /// IMDb trailer in Apple's player when available; YouTube only as a fallback.
    private func playTrailer() async {
        guard let detail = model?.detail else { return }
        loadingTrailer = true
        defer { loadingTrailer = false }
        if let imdbID = detail.imdbID, let video = await app.trailer(imdbID: imdbID) {
            TrailerPlayer.present(video.url, title: item.title)
        } else if let key = detail.trailerYouTubeKey, !app.isKidsActive {
            youtubeFallback = TrailerKey(key: key)
        }
    }
}

/// The title page's ⋯ menu: Mark as Watched / Unwatched for the movie, or the whole show (both while it's partly
/// watched). Guest keeps no marks: hidden.
private struct TitleMoreMenu: View {
    let item: CatalogItem
    @Environment(AppModel.self) private var app

    var body: some View {
        Menu {
            MarkWatchedItems(title: item, app: app)
        } label: {
            // A whole show being marked (TMDB lists its episodes first): a spinner till it's done.
            Group {
                if app.markingTitles.contains(item.tmdbID) {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "ellipsis").font(.headline)
                }
            }
            .frame(width: 44, height: 44)
            .foregroundStyle(.white)
            .glassCapsule()
            .contentShape(Circle())
        }
        .accessibilityLabel("More")
        .accessibilityValue(app.markingTitles.contains(item.tmdbID) ? "Marking" : "")
        .accessibilityIdentifier("title-more")
        .hiddenForGuest()
    }
}

struct BackButton: View {
    /// How far in from the leading edge of the safe area the visible circle reaches (8 + 8 + 44).
    static let visibleReach: CGFloat = 60
    @Environment(\.dismiss) private var dismiss
    /// Below the top bar when the bar would cover it (`MainView.backUnderBar`); 0 everywhere else.
    @Environment(\.backButtonDrop) private var drop

    var body: some View {
        Button { dismiss() } label: {
            Image(systemName: "chevron.left").font(.headline).frame(width: 44, height: 44).glassCapsule()
                // A forgiving touch area around the visible circle.
                .padding(8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, 8)
        .modifier(DropBelowBar(drop: drop))
        .accessibilityLabel("Back")
    }
}

private struct BackButtonDropKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }

extension EnvironmentValues {
    /// How far pushed pages' back button sits below its place, clear of a top bar that would cover it.
    var backButtonDrop: CGFloat {
        get { self[BackButtonDropKey.self] }
        set { self[BackButtonDropKey.self] = newValue }
    }
}

/// Moves the back button down by `drop`; with none (every full-width window) it's left exactly as it is.
private struct DropBelowBar: ViewModifier {
    let drop: CGFloat

    func body(content: Content) -> some View {
        if drop > 0 {
            content.padding(.top, drop)
        } else {
            content
        }
    }
}

/// "Part of the Star Wars Collection — Watch in order".
private struct CollectionCard: View {
    let collection: CollectionRef
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.narrowPane) private var narrowPane

    var body: some View {
        Button { router.openCollection(collection.id) } label: {
            Group {
                if narrowPane {
                    // The open iPhone Duo's narrow pane at large text sizes: "Watch in order" gives way to the
                    // chevron rather than breaking mid-word.
                    ViewThatFits(in: .horizontal) {
                        card(watchInOrder: true)
                        card(watchInOrder: false)
                    }
                } else {
                    card(watchInOrder: true)
                }
            }
            .padding(12)
            .glassRounded(16)
        }
        .buttonStyle(.lift)
        .frame(maxWidth: 640)
        .padding(.horizontal, Metrics.gutter(sizeClass))
    }

    private func card(watchInOrder: Bool) -> some View {
        HStack(spacing: 14) {
            // A Kids profile: no collection poster (it can show a part that isn't allowed; the parts aren't known here).
            RemoteImage(path: app.isKidsActive ? nil : collection.posterPath, size: "w185", seed: collection.name)
                .frame(width: 46, height: 69)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text("PART OF").font(.caption2.weight(.semibold)).tracking(2).foregroundStyle(.white.opacity(0.6))
                Text(collection.name).font(.headline).lineLimit(1)
            }
            Spacer(minLength: 8)
            if watchInOrder {
                Text("Watch in order").font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.8))
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.5))
        }
    }
}

/// How the title page lays out around an iPhone Duo's fold (`FoldStrips`). Everywhere without one (iPhone, iPad, Mac)
/// it's one column with no side insets: the page as it's always been.
enum TitleLayout: Equatable {
    /// Above a level fold: the backdrop's height (from the top of the screen to the strip) and the strip's height.
    struct Split: Equatable {
        var artHeight: CGFloat
        var gap: CGFloat
    }

    /// One column. `sides`: the side insets the words and rows stay inside while the backdrop runs under them (iPhone
    /// Duo, with the status bar in a strip down one side). `split`: a level fold crosses it.
    case column(sides: EdgeInsets, split: Split?)
    /// Two panes either side of an upright fold's strip (in the safe area's space).
    case panes(strip: CGRect)

    /// The narrowest either side of the fold may be, from the screen's edge to the strip, for two panes.
    static let minPane: CGFloat = 380

    /// `proxy`: the page's geometry (the safe area).
    static func measure(_ proxy: GeometryProxy, railEdge: HorizontalEdge?) -> TitleLayout {
        resolve(strips: FoldStrips.measure(proxy), size: proxy.size, safe: proxy.safeAreaInsets, railEdge: railEdge)
    }

    static func resolve(strips: FoldStrips, size: CGSize, safe: EdgeInsets, railEdge: HorizontalEdge?) -> TitleLayout {
        let screen = FoldStrips.screen(size: size, safe: safe)
        if let strip = strips.upright, strip.minX - screen.minX >= minPane, screen.maxX - strip.maxX >= minPane {
            return .panes(strip: strip)
        }
        let sides = StatusColumn.sides(safe, railEdge: railEdge)
        let split = strips.level.map { Split(artHeight: $0.minY - screen.minY, gap: $0.height) }
        return .column(sides: sides, split: split)
    }
}

/// A two-pane page's backdrop (title and collection pages): the whole screen, under every edge, darkening toward the
/// trailing pane (solid past it, where the episodes or titles are) and toward the bottom of the leading one (where the
/// words are). `crease`: where the fold is across the screen (0–1).
struct PaneBackdrop: View {
    let path: String?
    let seed: String
    let crease: CGFloat

    var body: some View {
        let fade = Theme.background
        ZStack {
            RemoteImage(path: path, size: "w1280", seed: seed)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            LinearGradient(stops: [.init(color: fade.opacity(0.25), location: 0),
                                   .init(color: fade.opacity(0.55), location: max(crease - 0.12, 0)),
                                   .init(color: fade.opacity(0.96), location: crease),
                                   .init(color: fade, location: min(crease + 0.1, 1))],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: fade.opacity(0.92), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

private struct WidePillsKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// The leading pane of the two-pane title page: its pill buttons share the width of their row.
    var widePills: Bool {
        get { self[WidePillsKey.self] }
        set { self[WidePillsKey.self] = newValue }
    }
}

extension View {
    /// A pill button's label that grows to share its row when `widePills` is on; otherwise left exactly as it is.
    func widePill() -> some View { modifier(WidePill()) }
}

private struct WidePill: ViewModifier {
    @Environment(\.widePills) private var wide

    func body(content: Content) -> some View {
        if wide {
            content.frame(maxWidth: .infinity)
        } else {
            content
        }
    }
}
