import AMDBKit
import SwiftUI

/// "Getting your profiles…" over the poster wall at launch, instead of Home, while put.io's profiles are read (Apple TV
/// asks Who's watching? every launch: `AppModel.showsProfilesLoading`); Who's watching? follows. When they can't be
/// read: "Couldn't load your profiles." with Try Again.
struct TVProfilesLoadingView: View {
    /// "Continue as Guest" (nil: not offered).
    var continueAsGuest: (() -> Void)?
    @Environment(AppModel.self) private var app
    @FocusState private var focused: Choice?

    private enum Choice: Hashable { case tryAgain, guest }

    private var failed: Bool { app.profileLoading == .failed }

    private var progress: Double {
        switch app.profileLoading {
        case let .loading(progress): progress
        case .ready: 1
        case .idle, .failed: 0
        }
    }

    var body: some View {
        ZStack {
            // As Who's watching?, which follows.
            PosterWall().overlay(Color.black.opacity(0.2).ignoresSafeArea())
            VStack(spacing: 50) {
                if failed { failure } else { loading }
            }
            .frame(maxWidth: 1100)
        }
        .animation(.snappy, value: failed)
        // Try Again takes focus as the failure shows (nothing behind this screen can).
        .onChange(of: failed, initial: true) { _, failed in
            if failed { Task { focused = .tryAgain } }
        }
    }

    private var loading: some View {
        VStack(spacing: 50) {
            Text("Getting your profiles…")
                .font(.system(size: 76, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            ProgressView(value: progress)
                .tint(.white)
                .frame(width: 640)
                .animation(.easeInOut(duration: 0.3), value: progress)
                .accessibilityLabel("Getting your profiles")
                .accessibilityIdentifier("profiles-loading-progress")
        }
        .transition(.opacity)
    }

    private var failure: some View {
        VStack(spacing: 50) {
            Text("Couldn't load your profiles.")
                .font(.system(size: 64, weight: .bold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 40) {
                Button { Task { await app.retryProfiles() } } label: { Text("Try Again").frame(minWidth: 300) }
                    .tvPill()
                    .focused($focused, equals: .tryAgain)
                    .accessibilityIdentifier("profiles-try-again")
                if let continueAsGuest {
                    Button(action: continueAsGuest) { Text("Continue as Guest").frame(minWidth: 300) }
                        .tvPill()
                        .focused($focused, equals: .guest)
                        .accessibilityIdentifier("profiles-guest")
                }
            }
            .focusSection()
        }
        .transition(.opacity)
    }
}
