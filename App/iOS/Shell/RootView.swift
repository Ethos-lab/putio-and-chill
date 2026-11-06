import AMDBKit
import SwiftUI

/// The app opens straight into browsing: put.io is only needed to play (Home and Library invite you to sign in).
/// Only a build without a TMDB token stops first, to ask for one.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @AppStorage("amdb.onboarded") private var onboarded = false
    /// The demo's welcome (`-demoOnboarding`) was finished in this launch.
    @State private var demoWelcomeDone = false

    var body: some View {
        Group {
            // put.io is optional: the app opens once the catalog works (browsing, media servers).
            if app.catalog != nil && !(DemoMode.showsOnboarding && !demoWelcomeDone) && (onboarded || DemoMode.isEnabled) {
                MainView()
            } else {
                WelcomeFlow(finish: {
                    withAnimation(.easeInOut(duration: 0.4)) {
                        onboarded = true
                        demoWelcomeDone = true
                    }
                })
            }
        }
        .animation(.easeInOut(duration: 0.3), value: app.catalog != nil && onboarded)
        .makeRoomSheet(app, router: router)
    }
}
