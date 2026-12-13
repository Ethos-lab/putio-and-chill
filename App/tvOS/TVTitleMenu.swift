import AMDBCore
import AMDBKit
import SwiftUI

/// The hold-Select menu of anything that stands for a movie or show: "Go to Movie" / "Go to Show" first, then the
/// place's own items (`extra`). With no title (an unmatched file) there is no Go to item. `TVPosterButton` uses this
/// by default, so a new poster grid gets it without asking.
struct TVTitleMenu<Extra: View>: ViewModifier {
    let item: CatalogItem?
    @ViewBuilder let extra: () -> Extra
    @Environment(TVRouter.self) private var router

    func body(content: Content) -> some View {
        content.contextMenu {
            if let item {
                Button(TVTitleMenu.goToTitle(item)) { router.showTitle(item) }
            }
            extra()
        }
    }

    static func goToTitle(_ item: CatalogItem) -> String { item.mediaType == .tv ? "Go to Show" : "Go to Movie" }
}

extension View {
    /// Hold-Select menu: "Go to Movie" / "Go to Show" first (when `item` is known), then `extra`.
    func tvTitleMenu<Extra: View>(_ item: CatalogItem?, @ViewBuilder extra: @escaping () -> Extra) -> some View {
        modifier(TVTitleMenu(item: item, extra: extra))
    }

    func tvTitleMenu(_ item: CatalogItem?) -> some View {
        modifier(TVTitleMenu(item: item, extra: { EmptyView() }))
    }

    /// The same for a file in the library: its matched title, none when it isn't matched.
    func tvTitleMenu<Extra: View>(_ entry: LibraryEntry, @ViewBuilder extra: @escaping () -> Extra) -> some View {
        modifier(TVTitleMenu(item: entry.titleItem, extra: extra))
    }
}
