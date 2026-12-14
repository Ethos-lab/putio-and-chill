import AMDBKit
import SwiftUI

/// Hides what the built-in Guest can't use (it keeps nothing): My List and rating buttons, the follow bell, Seen It,
/// an IMDb link (`AppModel.isGuest`).
private struct HiddenForGuest: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        if !app.isGuest { content }
    }
}

extension View {
    /// Gone while Guest is the profile in use.
    func hiddenForGuest() -> some View { modifier(HiddenForGuest()) }
}
