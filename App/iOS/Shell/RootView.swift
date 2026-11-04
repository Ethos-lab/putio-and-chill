import AMDBKit
import SwiftUI

/// The app opens straight into browsing: put.io is only needed to play (Home and Library invite you to sign in).
/// Only a build without a TMDB token stops first, to ask for one.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @AppStorage("amdb.onboarded") private var onboarded = false

    var body: some View {
        Group {
            // put.io is optional: the app opens once the catalog works (browsing, media servers).
            if app.catalog != nil && !DemoMode.showsOnboarding && (onboarded || DemoMode.isEnabled) {
                MainView()
            } else {
                OnboardingView()
            }
        }
        .animation(.easeInOut(duration: 0.3), value: app.catalog != nil && onboarded)
        .makeRoomSheet(app, router: router)
    }
}
