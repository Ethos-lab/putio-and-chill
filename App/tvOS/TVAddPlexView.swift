import AMDBCore
import AMDBKit
import SwiftUI

/// Connecting a Plex account from the couch: enter the code at plex.tv/link on a phone or computer.
struct TVAddPlexView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var signIn: PlexSignIn?
    /// The sign-in in flight: leaving the page (or Cancel) ends it, so nothing is added afterwards.
    @State private var running: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text("Add Plex Account").font(.system(size: 48, weight: .bold))
            if let model = signIn { content(model) } else { ProgressView() }
        }
        .frame(maxWidth: 1300, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .tvPageBackground()
        .modifier(TVBackGoesUp())
        .task {
            if signIn == nil {
                let model = PlexSignIn(registry: app.registry, demoCode: DemoMode.isEnabled ? "DEMO" : nil)
                signIn = model
                begin(model)
            }
        }
        .onDisappear { stop() }
        .onChange(of: signIn?.account) { _, added in
            if added != nil { stop(); dismiss() }
        }
    }

    @ViewBuilder private func content(_ model: PlexSignIn) -> some View {
        if let error = model.error {
            Text(error).font(.system(size: 30)).foregroundStyle(Theme.poor).accessibilityIdentifier("plex-error")
            HStack(spacing: 24) {
                Button("Try Again") { begin(model) }.tvPill().accessibilityIdentifier("plex-try-again")
                Button("Cancel", role: .cancel) { stop(); dismiss() }.tvPill().accessibilityIdentifier("plex-cancel")
            }
        } else if let code = model.code {
            Text(code)
                .font(.system(size: 140, weight: .semibold, design: .monospaced))
                .tracking(20)
                .accessibilityLabel("Code \(code.map(String.init).joined(separator: " "))")
                .accessibilityIdentifier("plex-code")
            Text("Go to plex.tv/link and enter this code.")
                .font(.system(size: 32)).foregroundStyle(TVMetrics.secondaryText)
            HStack(spacing: 14) {
                ProgressView()
                Text("Waiting for you to enter it").font(.system(size: 26)).foregroundStyle(TVMetrics.secondaryText)
            }
            Button("Cancel", role: .cancel) { stop(); dismiss() }.tvPill().accessibilityIdentifier("plex-cancel")
        } else {
            HStack(spacing: 14) {
                ProgressView()
                Text("Asking Plex for a code").font(.system(size: 28)).foregroundStyle(TVMetrics.secondaryText)
            }
            .accessibilityIdentifier("plex-working")
        }
    }

    private func begin(_ model: PlexSignIn) {
        running?.cancel()
        running = Task { await model.start() }
    }

    private func stop() {
        running?.cancel()
        running = nil
        signIn?.cancel()
        // A view that appears again (back to this page, the sheet reopened) starts a fresh sign-in.
        signIn = nil
    }
}
