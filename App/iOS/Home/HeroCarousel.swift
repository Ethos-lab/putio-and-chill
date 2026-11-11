import AMDBCore
import AMDBKit
import SwiftUI

struct HeroCarousel: View {
    let items: [CatalogItem]
    /// iPhone Duo: the artwork runs under the status bar's strip; the text and buttons stay this far in from the sides.
    var textInsets = EdgeInsets()
    /// iPhone Duo open: the hero's height and text width around the fold (`HeroFit`).
    var fit = HeroFit()
    @Environment(AmbientController.self) private var ambient
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.keyNavTab) private var tab
    @State private var index = 0

    /// Home is the tab showing, with nothing pushed over it. Hidden tabs stay mounted, so without this the carousel
    /// kept turning unseen and recoloring the glow behind whatever page was actually showing.
    private var isActive: Bool {
        let home = tab ?? .home
        return router.tab == home && router.isAtRoot(home)
    }

    var body: some View {
        TabView(selection: $index) {
            ForEach(Array(items.enumerated()), id: \.element.id) { offset, item in
                HeroPage(item: item, rank: offset + 1, textInsets: textInsets, textMaxWidth: fit.textMaxWidth,
                         textTop: fit.textTop).tag(offset)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .frame(height: fit.height ?? (sizeClass == .compact ? 520 : 640))
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: 4) {
                ForEach(items.indices, id: \.self) { dot in
                    Capsule().fill(.white.opacity(dot == index ? 1 : 0.35)).frame(width: dot == index ? 14 : 5, height: 4)
                }
            }
            .padding(.trailing, Metrics.gutter(sizeClass) + textInsets.trailing).padding(.bottom, 18)
            .animation(.snappy, value: index)
        }
        .onChange(of: index, initial: true) { _, current in
            if isActive, items.indices.contains(current) { ambient.focus(items[current]) }
        }
        // Back on Home: its hero colors the glow again (another page changed it meanwhile).
        .onChange(of: isActive) { _, active in
            if active, items.indices.contains(index) { ambient.focus(items[index]) }
        }
        .task(id: items.count) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, !items.isEmpty else { return }
                guard isActive else { continue }
                withAnimation(.easeInOut(duration: 0.6)) { index = (index + 1) % items.count }
            }
        }
    }
}

private struct HeroPage: View {
    let item: CatalogItem
    let rank: Int
    let textInsets: EdgeInsets
    let textMaxWidth: CGFloat?
    let textTop: CGFloat?
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.sideRailEdge) private var railEdge
    @State private var ratings: Ratings?

    var body: some View {
        let regular = sizeClass != .compact
        ZStack(alignment: .bottomLeading) {
            ZStack {
                RemoteImage(path: item.backdropPath, size: "w1280", seed: item.title)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                LinearGradient(colors: [Theme.background.opacity(regular ? 0.8 : 0.35), .clear], startPoint: .leading, endPoint: .trailing)
                // Scrim behind the text block so titles stay readable over bright artwork.
                LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: Theme.background.opacity(0.85), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.5),
                                         .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            heroText
                // iPhone Duo open: the text stays on the fold's leading side. nil (everywhere else) leaves it as it was.
                .capWidth(textMaxWidth)
                .padding(.horizontal, Metrics.gutter(sizeClass))
                .safeColumn(textInsets)
                .padding(.bottom, 44)
        }
        .task(id: item.id) {
            guard app.canFetchRatings, let catalog = app.catalog else { return }
            let imdbID = (try? await catalog.detail(item.mediaType, id: item.tmdbID))?.imdbID
            ratings = await app.ratings(imdbID: imdbID, tmdbID: item.tmdbID, kind: item.mediaType)
        }
    }

    /// The words and buttons. Above a level fold (`textTop`, the open iPhone Duo held upright) the hero is short, so
    /// they drop the overview, then the title's second line, then the year and ratings rather than run up under the
    /// tab bar. Everywhere else they're as they were.
    @ViewBuilder private var heroText: some View {
        if let textTop {
            ViewThatFits(in: .vertical) {
                textBlock(overview: true, titleLines: 2, meta: true)
                textBlock(overview: false, titleLines: 2, meta: true)
                textBlock(overview: false, titleLines: 1, meta: true)
                textBlock(overview: false, titleLines: 1, meta: false)
            }
            .padding(.top, textTop)
        } else {
            textBlock(overview: true, titleLines: 2, meta: true)
        }
    }

    private func textBlock(overview: Bool, titleLines: Int, meta: Bool) -> some View {
        let regular = sizeClass != .compact
        // iPhone Duo (artwork under the strip): the one-line labels end in "…" rather than being cut at the safe area.
        let oneLine: Int? = textInsets == EdgeInsets() ? nil : 1
        return VStack(alignment: .leading, spacing: 10) {
            Text("#\(rank) TRENDING · \(item.mediaType == .tv ? "SERIES" : "FILM")")
                .font(.caption.weight(.semibold)).tracking(2).foregroundStyle(.white.opacity(0.7))
                .lineLimit(oneLine)
            Text(item.title.uppercased())
                .font(.system(size: regular ? 58 : 34, weight: .ultraLight))
                .tracking(regular ? 5 : 2)
                .lineLimit(titleLines).minimumScaleFactor(0.6)
                .frame(maxWidth: regular ? 820 : 360, alignment: .leading)
            if meta {
                MetaLine(item: item, detail: nil, ratings: ratings)
                    .lineLimit(oneLine)
            }
            if overview, !item.overview.isEmpty {
                Text(item.overview).font(.callout).foregroundStyle(.white.opacity(0.8)).lineLimit(3)
                    .frame(maxWidth: 520, alignment: .leading)
            }
            buttons.padding(.top, 4)
        }
    }

    /// iPhone Duo: the primary button always shows its whole label on one line. When the row is short of room the
    /// others give way first: My List, then More Info, go icon-only (their accessibility labels stay); then the row
    /// breaks in two, the primary button on its own line (the largest text sizes). Elsewhere the row is as it was.
    @ViewBuilder private var buttons: some View {
        let compact = sizeClass == .compact
        if railEdge == nil {
            HStack(spacing: 10) {
                primaryButtonContent
                Button { router.open(item) } label: { Label("More Info", systemImage: "info.circle") }
                    .buttonStyle(.glassPill)
                MyListButton(item: item, iconOnly: compact)
            }
        } else {
            fittedButtons(compact: compact)
        }
    }

    private func fittedButtons(compact: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { primaryButton; moreInfoButton(iconOnly: false); MyListButton(item: item, iconOnly: compact) }
            HStack(spacing: 10) { primaryButton; moreInfoButton(iconOnly: false); MyListButton(item: item, iconOnly: true) }
            HStack(spacing: 10) { primaryButton; moreInfoButton(iconOnly: true); MyListButton(item: item, iconOnly: true) }
            VStack(alignment: .leading, spacing: 10) {
                primaryButton
                HStack(spacing: 10) { moreInfoButton(iconOnly: false); MyListButton(item: item, iconOnly: compact) }
            }
            VStack(alignment: .leading, spacing: 10) {
                primaryButton
                HStack(spacing: 10) { moreInfoButton(iconOnly: true); MyListButton(item: item, iconOnly: true) }
            }
        }
    }

    private func moreInfoButton(iconOnly: Bool) -> some View {
        Button { router.open(item) } label: {
            if iconOnly {
                // Sized like My List's icon; its ring would spill out of the pill at the largest text sizes.
                Image(systemName: "info.circle").font(.headline).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(width: 22, height: 22)
            } else {
                Label("More Info", systemImage: "info.circle")
            }
        }
        .buttonStyle(.glassPill)
        .accessibilityLabel("More Info")
    }

    /// One line; it shrinks a little before it would ever end in "…" (only when it's alone on its row and still too
    /// wide, at the largest text sizes).
    private var primaryButton: some View {
        primaryButtonContent.lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)
    }

    @ViewBuilder private var primaryButtonContent: some View {
        if item.mediaType == .movie, let entry = app.library.matching(tmdbID: item.tmdbID).first {
            let resume = app.library.resumeSeconds(for: entry)
            Button { router.play(entry, resumeFrom: resume) } label: {
                Label(resume >= 30 ? "Resume \(Format.clock(resume))" : "Play", systemImage: "play.fill")
            }
            .buttonStyle(.primaryPill)
        } else {
            Button { router.open(item) } label: {
                if app.canGet { Label("Get & Watch", systemImage: "play.fill") } else { Label("More Info", systemImage: "info.circle") }
            }
            .buttonStyle(.primaryPill)
        }
    }
}

struct MetaLine: View {
    let item: CatalogItem
    let detail: TitleDetail?
    var ratings: Ratings?

    var body: some View {
        let tmdb = detail?.item.voteAverage ?? item.voteAverage
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let year = item.year { Text(String(year)) }
                if let runtime = Format.runtime(detail?.runtimeMinutes) { Text("·"); Text(runtime) }
                if app.library.matching(tmdbID: item.tmdbID).isEmpty == false {
                    if item.year != nil || detail?.runtimeMinutes != nil { Text("·") }
                    Label("In your library", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.good)
                }
            }
            if RatingsBadges.hasAny(ratings, tmdb: tmdb) {
                RatingsBadges(ratings: ratings, tmdb: tmdb)
            }
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.white.opacity(0.75))
    }

    @Environment(AppModel.self) private var app
}

/// Where the hero and Home's text cards sit around the fold. Everywhere without a fold or side rail (iPhone, iPad,
/// Mac) it's all nil/0: today's heights (520/640), widths and spacing.
///
/// The fold comes from the system's division regions (iOS 27.1). A division region is the fold's strip with its
/// margins, not the halves either side: on the open iPhone Duo (951×669) it's (455.5, 0, 40×669), margins 20 either
/// side of the crease at 475.5; closed there is none. Lying flat it's inactive (the default query returns nothing),
/// so inactive ones count too: the crease is still there to read across.
/// - Upright fold (the open screen held wide): the hero's text, "Can't decide?" and the sign-in card end where the
///   strip starts; the hero is about 70% of the height so the next row shows under it.
/// - Level fold (the open screen held upright): the hero ends where the strip starts, so its text and buttons sit
///   above the fold, and what follows starts below the strip.
struct HeroFit: Equatable {
    /// The hero's height, measured from the top of the screen.
    var height: CGFloat?
    /// The widest the hero's text column and Home's text cards may be (each starts a gutter in from the leading side).
    var textMaxWidth: CGFloat?
    /// How far below the hero the next row starts at the least (a level fold's strip).
    var clearanceBelow: CGFloat = 0
    /// Above a level fold: how far down the hero's text must stay (the status and tab bars over the hero's top).
    var textTop: CGFloat?

    /// `proxy`: Home's own geometry (inside the safe area; Home's scroll view runs up under the top inset).
    static func measure(_ proxy: GeometryProxy, railEdge: HorizontalEdge?, sizeClass: UserInterfaceSizeClass?,
                        typeSize: DynamicTypeSize) -> HeroFit {
        var folds: [CGRect] = []
        if #available(iOS 27.1, *) {
            folds = proxy.reservedRegions(kind: .division, options: .includeInactive).map(\.frame)
        }
        return resolve(folds: folds, size: proxy.size, safe: proxy.safeAreaInsets, railEdge: railEdge,
                       gutter: Metrics.gutter(sizeClass), regular: sizeClass == .regular,
                       accessibilityText: typeSize.isAccessibilitySize)
    }

    /// The layout for these division frames (in the space of a view `size` big, `safe` in from the screen's edges).
    static func resolve(folds: [CGRect], size: CGSize, safe: EdgeInsets, railEdge: HorizontalEdge?, gutter: CGFloat,
                        regular: Bool, accessibilityText: Bool) -> HeroFit {
        // Regions that fit the screen as it is now: mid-fold the system briefly reports the inner screen's strip
        // (669 wide) on the closed one (466 wide).
        let screen = CGRect(x: -safe.leading, y: -safe.top, width: size.width + safe.leading + safe.trailing,
                            height: size.height + safe.top + safe.bottom)
        let current = folds.filter { screen.insetBy(dx: -1, dy: -1).contains($0) }

        if let level = current.filter({ $0.width > $0.height && $0.minY > screen.minY }).min(by: { $0.minY < $1.minY }) {
            // The hero runs from the top of the screen (under the top inset) to the strip.
            return HeroFit(height: level.minY - screen.minY, textMaxWidth: nil, clearanceBelow: level.height,
                           textTop: -screen.minY + 8)
        }
        let upright = current.filter { $0.height > $0.width && $0.minX > 0 }.map(\.minX).min()
        let wide = regular && size.width > size.height
        guard upright != nil || (wide && railEdge != nil) else { return HeroFit() }
        // From the text's leading edge (a gutter in) to where the strip starts; the strip's own margins keep the text
        // off the crease. No region yet (the first pass, or before iOS 27.1) on the open Duo: 420.
        let width = upright.map { max($0 - gutter, 0) } ?? 420
        // The largest text sizes need today's height for the hero's words (they'd run off its top at 70%).
        let height = wide && !accessibilityText ? (screen.height * 0.7).rounded() : nil
        return HeroFit(height: height, textMaxWidth: width)
    }
}
