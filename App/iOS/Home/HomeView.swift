import AMDBCore
import AMDBKit
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// iPhone Duo: the artwork runs under the status bar's strip on this side too.
    @Environment(\.sideRailEdge) private var railEdge
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var model: HomeModel?

    var body: some View {
        // The safe area's side insets, for the text kept inside it while the artwork goes under them.
        GeometryReader { proxy in
            let sides = StatusColumn.sides(proxy.safeAreaInsets, railEdge: railEdge)
            let fit = HeroFit.measure(proxy, railEdge: railEdge, sizeClass: sizeClass, typeSize: typeSize)
            ScrollView(.vertical, showsIndicators: false) {
                content(sides: sides, fit: fit)
            }
            .ignoresSafeArea(edges: railEdge == nil ? .top : [.top, .horizontal])
        }
        .ignoresSafeArea(.keyboard)
        .ambientBackground()
        .toolbar(.hidden, for: .navigationBar)
        .refreshable {
            await model?.load()
            await app.imdbWatchlist.load(force: true)
            await app.library.refresh(retryUnmatched: true)
        }
        .task {
            await app.imdbWatchlist.load()
            await app.loadWatchHistory()
        }
        // Back on Home: anything watched on another device lately (at most every 30 seconds).
        .onAppear { Task { await app.refreshContinueWatching(minInterval: 30) } }
        .task {
            guard model == nil, let catalog = app.catalog else { return }
            let home = HomeModel(catalog: catalog, store: app.store)
            model = home
            await home.load()
        }
    }

    /// `sides`: how far the text and rows stay in from each side (the safe area's, when the artwork goes under it).
    /// `fit`: the hero's height and the text's width around an iPhone Duo's fold (`HeroFit`).
    private func content(sides: EdgeInsets, fit: HeroFit) -> some View {
        VStack(alignment: .leading, spacing: 30) {
            // A Kids profile: only titles rated for the child's age, in every row below too.
            if let model, case let hero = app.kidsVisible(model.hero), !hero.isEmpty {
                HeroCarousel(items: hero, textInsets: sides, fit: fit)
                    // A level fold: the next row starts below its strip (the stack adds 30 itself).
                    .modifier(ExtraBottom(length: fit.clearanceBelow - 30))
            } else {
                Color.clear.frame(height: 160)
            }
            VStack(alignment: .leading, spacing: 30) {
                if !app.isSignedIn {
                    // Browsing works without an account; this is where Continue Watching will be after signing in.
                    SignInCard(title: "Play your put.io library here",
                               message: "Browse, save to My List and watch trailers now. Sign in with put.io to play the movies and shows in your account, pick up where you left off and download for offline viewing.")
                        .capWidth(fit.textMaxWidth)
                        .padding(.horizontal, Metrics.gutter(sizeClass))
                }
                // iPhone Duo: Continue Watching right under the hero, where its first row shows (the mockups); the
                // "Can't decide?" card follows it. Elsewhere the card comes first, as before.
                if railEdge == nil { SurpriseCard(maxWidth: fit.textMaxWidth) }
                continueWatching
                if railEdge != nil { SurpriseCard(maxWidth: fit.textMaxWidth) }
                // CatalogRowView filters for a Kids profile (and draws nothing when none is left).
                if !app.myList.items.isEmpty {
                    CatalogRowView(row: CatalogRow(id: "mylist", title: "My List", items: app.myList.items.map(\.catalogItem))) {
                        router.openMyList()
                    }
                }
                if !app.library.recentlyAdded.isEmpty {
                    EntryRowView(title: "New in Your Library", entries: app.library.recentlyAdded)
                }
                if !app.imdbWatchlist.items.isEmpty {
                    CatalogRowView(row: CatalogRow(id: "imdb", title: "IMDb Watchlist", items: Array(app.kidsVisible(app.imdbWatchlist.items).prefix(30)))) {
                        router.openIMDbWatchlist()
                    }
                }
                ForEach(model?.rows ?? []) { CatalogRowView(row: $0) }
                if let error = model?.error {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Couldn't load the catalog").font(.headline)
                        Text(error.message).font(.caption).foregroundStyle(.secondary)
                        Button("Retry") { Task { await model?.load() } }.buttonStyle(.glassPill)
                    }
                    .padding(20).glassRounded().padding(.horizontal, 24)
                }
            }
            .safeColumn(sides)
        }
        .padding(.bottom, 120)
    }

    @ViewBuilder private var continueWatching: some View {
        if LibraryLoadingRow.isShowing(app.library) {
            LibraryLoadingRow(title: "Your library", cardSize: CGSize(width: Metrics.poster(sizeClass), height: Metrics.poster(sizeClass) * 1.5),
                              gutter: Metrics.gutter(sizeClass))
        } else if case let cards = app.kidsVisible(app.library.continueWatchingCards), !cards.isEmpty {
            ContinueWatchingRow(cards: cards)
        }
    }
}

extension View {
    /// iPhone Duo: Home's text and rows stay in the safe area while its artwork runs under the status bar's strip.
    /// Without side insets (every other device) nothing changes.
    func safeColumn(_ insets: EdgeInsets) -> some View { modifier(SafeColumn(insets: insets)) }

    /// iPhone Duo: no wider than `width` (to keep text off the fold). With no cap the view is left exactly as it is: no
    /// frame is added, since even `.frame(maxWidth: nil)` changes how a pill's label wraps.
    func capWidth(_ width: CGFloat?) -> some View { modifier(MaxWidth(width: width)) }
}

private struct MaxWidth: ViewModifier {
    let width: CGFloat?

    func body(content: Content) -> some View {
        if let width {
            content.frame(maxWidth: width, alignment: .leading)
        } else {
            content
        }
    }
}

/// Extra room under a view when `length` is positive; otherwise the view is left as it is.
private struct ExtraBottom: ViewModifier {
    let length: CGFloat

    func body(content: Content) -> some View {
        if length > 0 {
            content.padding(.bottom, length)
        } else {
            content
        }
    }
}

/// Keeps a column inside the safe area's side insets even when a row is wider than the screen (the largest text
/// sizes): the column is exactly as wide as it's offered (`minWidth: 0`), so an over-wide row can't widen Home, and
/// what sticks out is cut at the safe area's side edges, not drawn under the time. Only sideways: focus rings and glows
/// above and below stay.
private struct SafeColumn: ViewModifier {
    let insets: EdgeInsets

    func body(content: Content) -> some View {
        if insets == EdgeInsets() {
            content
        } else {
            content
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .clipShape(SidesOnly())
                .padding(insets)
        }
    }
}

/// "Can't decide?": two cards as on Apple TV, Surprise Me (something new) and Blast from the Past (something watched
/// before), each with its own icon. Side by side when they fit, one under the other on a phone and at large text sizes.
private struct SurpriseCard: View {
    /// iPhone Duo open: the cards end before the fold, so their words don't run across it (`HeroFit.textMaxWidth`).
    var maxWidth: CGFloat?
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Can't decide?").font(.headline)
            if sizeClass == .compact {
                stacked
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { surprise; blast }.fixedSize(horizontal: false, vertical: true)
                    stacked
                }
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
        .capWidth(maxWidth)
        .padding(.horizontal, Metrics.gutter(sizeClass))
    }

    private var stacked: some View {
        VStack(spacing: 10) { surprise; blast }
    }

    private var surprise: some View {
        pickCard("Surprise Me", "Pick a mood. Get a great movie or series.", icon: "dice") { router.showSurprise = true }
    }

    private var blast: some View {
        pickCard("Blast from the Past", "Pick a mood. Watch a favorite again.", icon: "clock.arrow.circlepath") {
            router.showBlast = true
        }
    }

    private func pickCard(_ title: String, _ detail: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.title2).frame(width: 34).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail).font(.footnote).foregroundStyle(.white.opacity(0.65))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .frame(minHeight: 44)
            .glassRounded(18)
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.lift)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title). \(detail)")
    }
}

/// Clips at the left and right edges only (40 pt of room above and below).
struct SidesOnly: Shape {
    func path(in rect: CGRect) -> Path { Path(rect.insetBy(dx: 0, dy: -40)) }
}
