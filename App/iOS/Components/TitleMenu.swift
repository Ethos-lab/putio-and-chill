import AMDBCore
import AMDBKit
import SwiftUI

/// The long-press menu (right-click on the Mac) of anything that stands for a movie or show: "Go to Movie" / "Go to
/// Show" first, then the place's own items (`extra`). With no title (an unmatched file) there is no Go to item.
/// Every poster, card and row uses this, so a new place gets it by default.
struct TitleMenu<Extra: View>: ViewModifier {
    let item: CatalogItem?
    @ViewBuilder let extra: () -> Extra
    @Environment(Router.self) private var router

    func body(content: Content) -> some View {
        content.contextMenu {
            if let item {
                Button { router.showTitle(item) } label: {
                    Label(TitleMenu.goToTitle(item), systemImage: "info.circle")
                }
            }
            extra()
        }
    }

    static func goToTitle(_ item: CatalogItem) -> String { item.mediaType == .tv ? "Go to Show" : "Go to Movie" }
}

extension View {
    /// Long-press / right-click menu: "Go to Movie" / "Go to Show" first (when `item` is known), then `extra`.
    func titleMenu<Extra: View>(_ item: CatalogItem?, @ViewBuilder extra: @escaping () -> Extra) -> some View {
        modifier(TitleMenu(item: item, extra: extra))
    }

    func titleMenu(_ item: CatalogItem?) -> some View {
        modifier(TitleMenu(item: item, extra: { EmptyView() }))
    }

    /// A poster's menu: Go to, then Mark as Watched / Unwatched for the movie or the whole show.
    func posterMenu(_ item: CatalogItem?) -> some View {
        titleMenu(item) { if let item { MarkTitleItems(item: item) } }
    }

    /// The same for a file in the library: its matched title, none when it isn't matched.
    func titleMenu(_ entry: LibraryEntry) -> some View {
        modifier(TitleMenu(item: entry.titleItem, extra: { EmptyView() }))
    }

    func titleMenu<Extra: View>(_ entry: LibraryEntry, @ViewBuilder extra: @escaping () -> Extra) -> some View {
        modifier(TitleMenu(item: entry.titleItem, extra: extra))
    }
}

extension DownloadRecord {
    /// The movie or show this download is a copy of; nil when it isn't matched.
    var titleItem: CatalogItem? {
        guard let tmdbID, let kind else { return nil }
        return CatalogItem(tmdbID: tmdbID, mediaType: kind, title: title, posterPath: posterPath)
    }
}
