import SwiftUI

/// A link or a route to something a Kids profile doesn't show.
struct KidsUnavailableView: View {
    var body: some View {
        ContentUnavailableView("Not available in this profile", systemImage: "lock.fill")
            .accessibilityIdentifier("kids-unavailable")
    }
}
