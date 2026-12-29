import AMDBCore
import AMDBKit
import SwiftUI

/// A franchise in release order ("watch in order").
struct CollectionPage: View {
    let collectionID: Int
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(AmbientController.self) private var ambient
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// iPhone Duo: the backdrop runs under the status bar's strip on that side too.
    @Environment(\.sideRailEdge) private var railEdge
    @State private var detail: CollectionDetail?
    @State private var failed = false

    var body: some View {
        GeometryReader { proxy in
            // iPhone Duo open: two panes either side of the fold, once there's something to show in them.
            switch TitleLayout.measure(proxy, railEdge: railEdge) {
            case let .panes(strip) where detail != nil:
                panes(detail!, strip: strip, proxy: proxy)
                    .overlay(alignment: .topLeading) { BackButton() }
            case let .column(sides, split):
                page(sides: sides, split: split)
                    .overlay(alignment: .topLeading) { BackButton() }
            case .panes:
                page(sides: StatusColumn.sides(proxy.safeAreaInsets, railEdge: railEdge), split: nil)
                    .overlay(alignment: .topLeading) { BackButton() }
            }
        }
        .ambientBackground()
        .toolbar(.hidden, for: .navigationBar)
        .task {
            guard detail == nil, let catalog = app.catalog else { return }
            do {
                detail = try await catalog.collection(id: collectionID)
            } catch {
                failed = true
            }
        }
        // Follows the ratings in a Kids profile (`art`).
        .onChange(of: detail.map(art), initial: true) { _, path in
            if let detail { ambient.focus(path: path ?? nil, seed: detail.name) }
        }
    }

    /// The collection's own backdrop and overview speak for every part: a Kids profile shows them only when every part
    /// is allowed. Otherwise the backdrop is the first allowed part's, and there's no overview.
    private func showsOwn(_ detail: CollectionDetail) -> Bool {
        app.kidsVisible(detail.parts).count == detail.parts.count
    }

    private func art(_ detail: CollectionDetail) -> String? {
        showsOwn(detail) ? detail.backdropPath : app.kidsVisible(detail.parts).first?.backdropPath
    }

    private func shownOverview(_ detail: CollectionDetail) -> String {
        showsOwn(detail) ? detail.overview : ""
    }

    /// One column. `sides`: iPhone Duo's side insets, which the words and rows stay inside while the backdrop runs
    /// under them. `split`: a level fold (the open iPhone Duo held upright): the backdrop and its words end above the
    /// strip and the overview starts below it.
    private func page(sides: EdgeInsets, split: TitleLayout.Split?) -> some View {
        let regular = sizeClass != .compact
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                if let detail {
                    ZStack(alignment: .bottomLeading) {
                        RemoteImage(path: art(detail), size: "w1280", seed: detail.name)
                            .frame(height: split?.artHeight ?? (regular ? 440 : 300))
                            .frame(maxWidth: .infinity)
                            .clipped()
                            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.45),
                                                         .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                        heading(detail)
                            .padding(.horizontal, Metrics.gutter(sizeClass))
                            .safeColumn(sides)
                            .padding(.bottom, 12)
                    }
                    // Past the fold's strip (the stack adds 18 itself).
                    .padding(.bottom, split.map { max($0.gap - 18, 0) } ?? 0)
                    if !shownOverview(detail).isEmpty {
                        overview(detail)
                            .frame(maxWidth: 760, alignment: .leading)
                            .padding(.horizontal, Metrics.gutter(sizeClass))
                            .safeColumn(sides)
                    }
                    rows(detail)
                        .frame(maxWidth: 900)
                        .padding(.horizontal, Metrics.gutter(sizeClass))
                        .safeColumn(sides)
                } else if failed {
                    Text("Couldn't load this collection.").foregroundStyle(.secondary).padding(.top, 120).frame(maxWidth: .infinity)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 160)
                }
            }
            .padding(.bottom, 120)
        }
        .ignoresSafeArea(edges: sides == EdgeInsets() ? .top : [.top, .horizontal])
    }

    /// iPhone Duo open, held wide: the backdrop fills the screen; the name and overview in the leading pane, the
    /// titles in the trailing one, each scrolling on its own and ending at the fold's strip.
    private func panes(_ detail: CollectionDetail, strip: CGRect, proxy: GeometryProxy) -> some View {
        let size = proxy.size
        let screen = FoldStrips.screen(size: size, safe: proxy.safeAreaInsets)
        let trailing = max(size.width - strip.maxX, 0)
        return ZStack(alignment: .topLeading) {
            PaneBackdrop(path: art(detail), seed: detail.name, crease: (strip.midX - screen.minX) / max(screen.width, 1))
            HStack(spacing: 0) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        heading(detail)
                        if !shownOverview(detail).isEmpty { overview(detail) }
                    }
                    .padding(.horizontal, Metrics.gutter(sizeClass))
                    // Clear of the back button above; at the bottom of the pane when it's shorter.
                    .padding(.top, 68)
                    .padding(.bottom, 24)
                    .frame(minHeight: size.height, alignment: .bottomLeading)
                }
                .frame(width: max(strip.minX, 0))
                Color.clear.frame(width: strip.width)
                ScrollView(.vertical, showsIndicators: false) {
                    rows(detail)
                        .padding(.horizontal, Metrics.gutter(.compact))
                        .frame(width: trailing, alignment: .leading)
                        .padding(.top, 24)
                        .padding(.bottom, 40)
                }
                .frame(width: trailing)
                // About as wide as an iPhone: the rows take the iPhone layout.
                .environment(\.horizontalSizeClass, .compact)
            }
        }
    }

    /// "COLLECTION", the name and how many titles.
    private func heading(_ detail: CollectionDetail) -> some View {
        let regular = sizeClass != .compact
        return VStack(alignment: .leading, spacing: 6) {
            Text("COLLECTION").font(.caption.weight(.semibold)).tracking(3).foregroundStyle(.white.opacity(0.7))
            Text(detail.name.replacingOccurrences(of: " Collection", with: "").uppercased())
                .font(.system(size: regular ? 52 : 32, weight: .ultraLight)).tracking(regular ? 4 : 2)
                .lineLimit(2).minimumScaleFactor(0.6)
            Text("\(app.kidsVisible(detail.parts).count) titles · watch in release order")
                .font(.footnote).foregroundStyle(.white.opacity(0.65))
        }
    }

    private func overview(_ detail: CollectionDetail) -> some View {
        Text(shownOverview(detail)).font(.callout).foregroundStyle(.white.opacity(0.8))
    }

    private func rows(_ detail: CollectionDetail) -> some View {
        VStack(spacing: sizeClass != .compact ? 12 : 8) {
            // A Kids profile: only the titles rated for the child's age.
            ForEach(Array(app.kidsVisible(detail.parts).enumerated()), id: \.element.id) { index, item in
                CollectionRow(index: index + 1, item: item)
            }
        }
    }
}

private struct CollectionRow: View {
    let index: Int
    let item: CatalogItem
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let regular = sizeClass != .compact
        Button { router.open(item) } label: {
            HStack(spacing: regular ? 18 : 12) {
                Text("\(index)")
                    .font(.system(size: regular ? 34 : 24, weight: .heavy, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: regular ? 52 : 34, alignment: .trailing)
                RemoteImage(path: item.posterPath, size: "w185", seed: item.title)
                    .frame(width: regular ? 76 : 56, height: regular ? 114 : 84)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title).font(regular ? .title3.weight(.semibold) : .headline).lineLimit(2)
                    HStack(spacing: 8) {
                        Text(item.year.map(String.init) ?? "Upcoming")
                        if let vote = item.voteAverage, vote > 0 { Label(String(format: "%.1f", vote), systemImage: "star.fill") }
                        if !app.library.matching(tmdbID: item.tmdbID).isEmpty {
                            Label("In your library", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.good)
                        }
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white.opacity(0.65))
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.3))
            }
            .padding(regular ? 14 : 10)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.lift)
        .posterMenu(item)
        .accessibilityLabel("\(index). \(item.title)")
    }
}
