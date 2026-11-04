import AMDBCore
import AMDBKit
import SwiftUI

/// Connecting a Jellyfin server from the couch: its address, then Quick Connect (a code to enter on a phone or
/// computer) or, second, a username and password.
struct TVAddJellyfinView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var signIn: JellyfinSignIn?
    @State private var address: String
    @State private var username = ""
    @State private var password = ""
    @State private var usingPassword = false
    /// The address `serverName` was read for; editing the field hides the server until Continue checks it again.
    @State private var checkedAddress: String?
    @State private var quickConnect: Task<Void, Never>?
    /// The password sign-in in flight: closing the page (or Cancel) ends it, so the server isn't added afterwards.
    @State private var signingIn: Task<Void, Never>?
    @State private var checking: Task<Void, Never>?

    /// `address` prefills the field (signing in again to a server already listed).
    init(address: String = "") { _address = State(initialValue: address) }

    var body: some View {
        Group {
            if let model = signIn { content(model) } else { ProgressView() }
        }
        .frame(maxWidth: 1300)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .tvPageBackground()
        .modifier(TVBackGoesUp())
        .task { if signIn == nil { signIn = JellyfinSignIn(registry: app.registry) } }
        .onDisappear { stop() }
        .onChange(of: signIn?.addedServer) { _, added in
            if added != nil { stop(); dismiss() }
        }
    }

    private func content(_ model: JellyfinSignIn) -> some View {
        let checked = model.serverName != nil && checkedAddress == address
        return Form {
            Section {
                TextField("http://192.168.1.10:8096", text: $address)
                    .autocorrectionDisabled()
                    .onSubmit { check(model) }
                    .accessibilityIdentifier("jellyfin-address")
                Button { check(model) } label: {
                    HStack {
                        Text("Continue")
                        if model.isWorking, model.serverName == nil { Spacer(); ProgressView() }
                    }
                }
                .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || model.isWorking)
                .accessibilityIdentifier("jellyfin-continue")
            } header: {
                Text("Server address")
            } footer: {
                Text("Use the address you open Jellyfin with. http:// works on your home network; anywhere else needs https://.")
            }

            if checked, let name = model.serverName {
                Section {
                    Label(name, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.good)
                    if let code = model.code {
                        quickConnectCard(code)
                    } else if !usingPassword, model.quickConnectAvailable {
                        Button { startQuickConnect(model) } label: { Label("Use Quick Connect", systemImage: "qrcode") }
                            .accessibilityIdentifier("jellyfin-quick-connect")
                    }
                    if !usingPassword {
                        Button { stop(); usingPassword = true } label: { Label("Sign in with password", systemImage: "key") }
                            .accessibilityIdentifier("jellyfin-password")
                    }
                } header: {
                    Text("Server")
                }
                if usingPassword || !model.quickConnectAvailable {
                    Section {
                        TextField("Username", text: $username)
                            .textContentType(.username).autocorrectionDisabled()
                        SecureField("Password", text: $password).textContentType(.password)
                        Button {
                            startSignIn(model)
                        } label: {
                            HStack { Text("Sign In"); if model.isWorking { Spacer(); ProgressView() } }
                        }
                        .disabled(username.trimmingCharacters(in: .whitespaces).isEmpty || model.isWorking)
                        .accessibilityIdentifier("jellyfin-sign-in")
                    }
                }
            }

            if let error = model.error {
                Section { Text(error).foregroundStyle(Theme.poor) }
            }
        }
    }

    private func quickConnectCard(_ code: String) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(code)
                .font(.system(size: 110, weight: .semibold, design: .monospaced))
                .tracking(14)
                .accessibilityLabel("Code \(code.map(String.init).joined(separator: " "))")
                .accessibilityIdentifier("jellyfin-code")
            Text("On your phone or computer, open Jellyfin → your profile → Quick Connect and enter this code.")
                .font(.system(size: 28)).foregroundStyle(TVMetrics.secondaryText)
            HStack(spacing: 14) {
                ProgressView()
                Text("Waiting for approval").font(.system(size: 26)).foregroundStyle(TVMetrics.secondaryText)
            }
            Button("Cancel", role: .cancel) { stop() }
                .accessibilityIdentifier("jellyfin-cancel")
        }
        .padding(.vertical, 10)
    }

    private func check(_ model: JellyfinSignIn) {
        stop()
        usingPassword = false
        let typed = address
        checking = Task {
            await model.check(address: typed)
            guard !Task.isCancelled else { return }
            checkedAddress = typed
            // Quick Connect first: the code appears as soon as the server is found.
            if model.serverName != nil, model.quickConnectAvailable, typed == address { startQuickConnect(model) }
        }
    }

    private func startQuickConnect(_ model: JellyfinSignIn) {
        quickConnect?.cancel()
        quickConnect = Task { await model.startQuickConnect() }
    }

    private func startSignIn(_ model: JellyfinSignIn) {
        signingIn?.cancel()
        let user = username.trimmingCharacters(in: .whitespaces), password = password
        signingIn = Task { await model.signIn(username: user, password: password) }
    }

    /// Ends whatever is still waiting: the address check, a Quick Connect, a password sign-in.
    private func stop() {
        checking?.cancel()
        checking = nil
        quickConnect?.cancel()
        quickConnect = nil
        signingIn?.cancel()
        signingIn = nil
    }
}
