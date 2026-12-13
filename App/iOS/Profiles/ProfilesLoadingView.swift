import AMDBKit
import SwiftUI

/// "Getting your profiles…" over the poster wall, instead of Home, while put.io's profiles are read on a device with
/// none remembered (`AppModel.showsProfilesLoading`); Who's watching? follows. When they can't be read:
/// "Couldn't load your profiles." with Try Again.
struct ProfilesLoadingView: View {
    /// "Continue as Guest" (nil: not offered).
    var continueAsGuest: (() -> Void)?
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var compact: Bool { sizeClass == .compact }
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
            PosterWall()
            VStack(spacing: compact ? 22 : 28) {
                if failed { failure } else { loading }
            }
            .frame(maxWidth: 420)
            .padding(.horizontal, 32)
        }
        .animation(.snappy, value: failed)
    }

    private var loading: some View {
        VStack(spacing: compact ? 22 : 28) {
            Text("Getting your profiles…")
                .font(.system(size: compact ? 28 : 34, weight: .bold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            ProgressView(value: progress)
                .tint(.white)
                .frame(maxWidth: 300)
                .animation(.easeInOut(duration: 0.3), value: progress)
                .accessibilityLabel("Getting your profiles")
                .accessibilityIdentifier("profiles-loading-progress")
        }
        .transition(.opacity)
    }

    private var failure: some View {
        VStack(spacing: compact ? 22 : 28) {
            Text("Couldn't load your profiles.")
                .font(.system(size: compact ? 26 : 32, weight: .bold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 14) {
                Button("Try Again") { Task { await app.retryProfiles() } }
                    .buttonStyle(.glassPill)
                    .accessibilityIdentifier("profiles-try-again")
                if let continueAsGuest {
                    Button("Continue as Guest", action: continueAsGuest)
                        .buttonStyle(.glassPill)
                        .accessibilityIdentifier("profiles-guest")
                }
            }
        }
        .transition(.opacity)
    }
}
