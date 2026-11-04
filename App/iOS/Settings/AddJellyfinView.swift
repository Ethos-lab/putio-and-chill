import AMDBCore
import AMDBKit
import SwiftUI

/// Connecting a Jellyfin server: its address, then Quick Connect or a username and password.
struct AddJellyfinView: View {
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
    /// The address check in flight: a newer Continue or closing the sheet ends it.
    @State private var checking: Task<Void, Never>?
    /// The password sign-in in flight: closing the sheet (Cancel) ends it, so the server isn't added afterwards.
    @State private var signingIn: Task<Void, Never>?
    @FocusState private var addressFocused: Bool

    /// `address` prefills the field (signing in again to a server already listed).
    init(address: String = "") { _address = State(initialValue: address) }

    var body: some View {
        NavigationStack {
            Form {
                if let model = signIn {
                    content(model)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.sheet)
            .tint(Theme.good)
            .navigationTitle("Add Jellyfin Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { stop(); dismiss() } }
            }
        }
        .presentationDetents([.large])
        .onAppear { if signIn == nil { signIn = JellyfinSignIn(registry: app.registry) } }
        .onDisappear { stop() }
        .onChange(of: signIn?.addedServer) { _, added in
            if added != nil { stop(); dismiss() }
        }
    }

    @ViewBuilder private func content(_ model: JellyfinSignIn) -> some View {
        Section {
            TextField("http://192.168.1.10:8096", text: $address)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.continue)
                .focused($addressFocused)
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

        if let name = model.serverName, checkedAddress == address {
            Section {
                Label(name, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.good)
                if let code = model.code {
                    quickConnectCard(code)
                } else if !usingPassword {
                    if model.quickConnectAvailable {
                        Button { startQuickConnect(model) } label: { Label("Use Quick Connect", systemImage: "qrcode") }
                            .accessibilityIdentifier("jellyfin-quick-connect")
                        Button { usingPassword = true } label: { Label("Sign in with password", systemImage: "key") }
                            .accessibilityIdentifier("jellyfin-password")
                    }
                }
            } header: {
                Text("Server")
            }
            if usingPassword || !model.quickConnectAvailable, model.code == nil, checkedAddress == address {
                Section {
                    TextField("Username", text: $username)
                        .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password", text: $password).textContentType(.password)
                    Button {
                        startSignIn(model)
                    } label: {
                        HStack { Text("Sign In"); if model.isWorking { Spacer(); ProgressView() } }
                    }
                    .disabled(username.trimmingCharacters(in: .whitespaces).isEmpty || model.isWorking)
                }
            }
        }

        if let error = model.error {
            Section { Text(error).font(.footnote).foregroundStyle(Theme.poor) }
        }
    }

    private func quickConnectCard(_ code: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(code)
                .font(.system(size: 44, weight: .semibold, design: .monospaced))
                .tracking(6)
                .accessibilityIdentifier("jellyfin-code")
            Text("In Jellyfin, open your profile → Quick Connect and enter this code.")
                .font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                ProgressView()
                Text("Waiting for approval").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { stop() }
            }
        }
        .padding(.vertical, 6)
    }

    private func check(_ model: JellyfinSignIn) {
        stop()
        usingPassword = false
        addressFocused = false
        let typed = address
        checking = Task {
            await model.check(address: typed)
            guard !Task.isCancelled else { return }
            checkedAddress = typed
        }
    }

    private func startSignIn(_ model: JellyfinSignIn) {
        signingIn?.cancel()
        let user = username.trimmingCharacters(in: .whitespaces), password = password
        signingIn = Task { await model.signIn(username: user, password: password) }
    }

    private func startQuickConnect(_ model: JellyfinSignIn) {
        quickConnect?.cancel()
        quickConnect = Task { await model.startQuickConnect() }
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
