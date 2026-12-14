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
    /// A profile was picked there and the switch is under way.
    @State private var switchingHere = false

    var body: some View {
        Group {
            // put.io is optional: the app opens once the catalog works (browsing, media servers).
            if app.catalog != nil && !(DemoMode.showsOnboarding && !demoWelcomeDone) && (onboarded || DemoMode.isEnabled) {
                // Over the app rather than instead of it: its start-up work (the library, links, the profile check)
                // keeps going, and it's ready the moment a profile is picked.
                ZStack {
                    MainView()
                        .readsSideRailEdge()
                        .accessibilityHidden(router.picking || app.showsProfilesLoading)
                    // Who's watching? once the profiles are read (it may have been asked for from this device's copies).
                    if router.picking && !app.showsProfilesLoading {
                        ProfilePicker(finish: {
                            switchingHere = false
                            // Still needed (the profile picked went away meanwhile): it stays.
                            guard !app.needsPicker else { return }
                            router.picking = false
                        }, switching: { switchingHere = true })
                            .transition(.opacity)
                            .zIndex(1)
                    }
                    // A device with no profile remembered: "Getting your profiles…" instead of Home, then Who's
                    // watching?. When they can't be read, "Continue as Guest" opens the app as Guest.
                    if app.showsProfilesLoading {
                        ProfilesLoadingView(continueAsGuest: {
                            Task {
                                await app.continueAsGuest()
                                // Guest follows no shows: the last profile's alerts go.
                                await EpisodeAlertScheduler.reschedule(app)
                            }
                        })
                            .transition(.opacity)
                            .zIndex(2)
                    }
                }
                // Not `withAnimation` where `picking` changes: called from the pick's task right after `switchingHere`
                // changed, it updated the view at once and the change to `picking` that followed was sometimes never
                // shown (Who's watching? stayed up over the profile just picked).
                .animation(.easeInOut(duration: 0.35), value: router.picking)
                .animation(.easeInOut(duration: 0.35), value: app.showsProfilesLoading)
                .onChange(of: app.needsPicker, initial: true) { _, needed in
                    // Shown until the switch is done (needsPicker turns false as soon as it starts).
                    if needed {
                        router.picking = true
                    } else if !switchingHere {
                        // Picked elsewhere (Who's watching? opened from Home or Settings was still up).
                        router.picking = false
                    }
                }
                .onChange(of: app.profiles.isEnabled) { _, enabled in
                    if !enabled { router.picking = false }
                }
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
