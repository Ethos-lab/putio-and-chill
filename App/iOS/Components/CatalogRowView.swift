import AMDBCore
import AMDBKit
import SwiftUI

struct CatalogRowView: View {
    let row: CatalogRow
    /// Shows "See all" next to the title when set.
    var seeAll: (() -> Void)?
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        // A Kids profile: only titles rated for the child's age, and no row at all when none is.
        let items = app.kidsVisible(row.items)
        if !items.isEmpty {
            content(items)
        }
    }

    private func content(_ items: [CatalogItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(row.title).font(.title3.weight(.semibold))
                Spacer()
                if let seeAll {
                    Button("See all", action: seeAll)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .accessibilityLabel("See all \(row.title)")
                }
            }
            .padding(.horizontal, Metrics.gutter(sizeClass))
            Shelf {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items) { item in
                        Button { router.open(item) } label: { PosterCard(item: item, width: Metrics.poster(sizeClass)) }
                            .buttonStyle(.lift)
                            .posterMenu(item)
                    }
                }
                .padding(.horizontal, Metrics.gutter(sizeClass))
            }
        }
    }
}

struct EntryRowView: View {
    let title: String
    let entries: [LibraryEntry]
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        // A Kids profile: only matched files whose title is rated for the child's age.
        let shown = app.kidsVisible(entries)
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.title3.weight(.semibold)).padding(.horizontal, Metrics.gutter(sizeClass))
                Shelf {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(shown) { entry in EntryCard(entry: entry, width: Metrics.poster(sizeClass)) }
                    }
                    .padding(.horizontal, Metrics.gutter(sizeClass))
                }
            }
        }
    }
}

/// A file in put.io (Continue Watching, Recently Added): tap plays it; touch and hold (right-click on the Mac) opens a
/// menu: its movie or show page first, then Play / Resume (with `remove`, also Remove from Continue Watching).
struct EntryCard: View {
    let entry: LibraryEntry
    let width: CGFloat
    var remove: (() -> Void)?
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router

    var body: some View {
        let resume = app.library.startSeconds(for: entry)
        Button { router.play(entry, resumeFrom: resume) } label: {
            LibraryPoster(entry: entry, width: width, resumeSeconds: resume,
                          watched: app.library.watchedFraction(for: entry), left: app.library.remainingSeconds(for: entry),
                          isWatched: app.library.isWatched(entry))
        }
        .buttonStyle(.lift)
        .titleMenu(entry) {
            Button { router.play(entry, resumeFrom: resume) } label: {
                Label(resume >= 30 ? "Resume" : "Play", systemImage: "play.fill")
            }
            MarkEntryItems(entry: entry)
            if let remove {
                Button("Remove from Continue Watching", systemImage: "eye.slash", role: .destructive, action: remove)
            }
        }
        .accessibilityHint(entry.titleItem == nil ? "Plays it" : "Plays it. Touch and hold for details")
        .accessibilityAction(named: entry.match?.mediaType == .tv ? "Show details" : "Movie details") {
            if let item = entry.titleItem { router.showTitle(item) }
        }
    }
}
