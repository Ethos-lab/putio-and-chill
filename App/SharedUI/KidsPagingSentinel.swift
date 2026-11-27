import SwiftUI

/// The end of a paged grid in a Kids profile. A page whose titles are all hidden adds nothing to scroll to, so this
/// asks for the next one itself: when it comes into view, and again each time `key` (the count loaded) changes. The
/// grid puts it in only while there's more to load and no loaded title is still waiting for its rating.
struct KidsPagingSentinel: View {
    let key: Int
    let loadMore: () async -> Void

    var body: some View {
        Color.clear.frame(width: 1, height: 1)
            .task(id: key) { await loadMore() }
    }
}
