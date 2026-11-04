import AMDBCore
import AMDBKit
import SwiftUI

/// Connecting a Plex account: a code to enter at plex.tv/link, then the account and its servers are added.
struct AddPlexView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var signIn: PlexSignIn?
    /// The sign-in in flight: Cancel or closing the sheet ends it, so nothing is added afterwards.
    @State private var running: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                if let model = signIn { content(model) }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.sheet)
            .tint(Theme.good)
            .navigationTitle("Add Plex Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { stop(); dismiss() } }
            }
        }
        .presentationDetents([.large])
        .onAppear {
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
            Section {
                Text(error).foregroundStyle(Theme.poor).accessibilityIdentifier("plex-error")
                Button("Try Again") { begin(model) }.accessibilityIdentifier("plex-try-again")
            }
        } else if let code = model.code {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    Text(code)
                        .font(.system(size: 64, weight: .semibold, design: .monospaced))
                        .tracking(10)
                        .minimumScaleFactor(0.6).lineLimit(1)
                        .accessibilityLabel("Code \(code.map(String.init).joined(separator: " "))")
                        .accessibilityIdentifier("plex-code")
                    Text("Go to plex.tv/link and enter this code.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Waiting for you to enter it").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
                Button { openURL(PlexSignIn.linkURL) } label: { Label("Open plex.tv/link", systemImage: "safari") }
                    .accessibilityIdentifier("plex-open-link")
                Button("Cancel", role: .cancel) { stop(); dismiss() }
                    .accessibilityIdentifier("plex-cancel")
            }
        } else {
            Section {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Asking Plex for a code").foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("plex-working")
            }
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
