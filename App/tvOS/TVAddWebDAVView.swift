import AMDBCore
import AMDBKit
import SwiftUI

/// Adding a WebDAV server from the couch: the address, an optional sign-in and name, typed with the tvOS keyboard.
/// With `editing`, the listed server's name, username and password (its address stays). Not in the demo. The sign-in
/// fields carry no username/password content types, and the password field is emptied (and that's on screen) before
/// anything is saved and before the page closes, as in `AddWebDAVView`: the password stays on this device.
struct TVAddWebDAVView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var setup: WebDAVSetup?
    @State private var address: String
    @State private var name: String
    @State private var username: String
    @State private var password = ""
    @State private var task: Task<Void, Never>?
    /// A save is going on (the check, emptying the field, saving).
    @State private var saving = false
    /// The check passed and it's being saved: the form can't be closed until that's done (a slow check can still be
    /// cancelled).
    @State private var committing = false
    @State private var hop = RenderHop()
    private let editing: WebDAVServer?
    private let onRemove: (() -> Void)?

    init(editing: WebDAVServer? = nil, onRemove: (() -> Void)? = nil) {
        self.editing = editing
        self.onRemove = onRemove
        _address = State(initialValue: editing?.address.absoluteString ?? "")
        _name = State(initialValue: editing?.name ?? "")
        _username = State(initialValue: editing?.username ?? "")
    }

    var body: some View {
        Group {
            if let setup { content(setup) } else { ProgressView() }
        }
        .frame(maxWidth: 1300)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .tvPageBackground()
        .modifier(TVBackGoesUp())
        .navigationTitle(editing == nil ? "Add WebDAV Server" : "Edit WebDAV Server")
        .renderHop(hop)
        .task { if setup == nil { setup = WebDAVSetup(registry: app.registry) } }
        .onDisappear { task?.cancel() }
        .onChange(of: setup?.saved) { _, saved in if saved != nil { close() } }
    }

    /// Empties the password field, then closes once that's on screen.
    private func close() {
        Task { @MainActor in
            await clearPassword()
            dismiss()
        }
    }

    /// Empties the password field and returns once the emptied field is on screen.
    private func clearPassword() async {
        guard !password.isEmpty else { return }
        password = ""
        await hop.next()
    }

    private func content(_ setup: WebDAVSetup) -> some View {
        Form {
            Section {
                TextField("192.168.1.20:5005", text: $address)
                    .autocorrectionDisabled()
                    .disabled(editing != nil)
                    .accessibilityIdentifier("webdav-address")
            } header: {
                Text("Server address")
            } footer: {
                Text("The address of the WebDAV share. Outside your home network it needs https://.")
            }
            Section {
                TextField("Username (optional)", text: $username)
                    .textContentType(nil).autocorrectionDisabled()
                    .accessibilityIdentifier("webdav-username")
                SecureField("Password", text: $password)
                    .textContentType(.oneTimeCode).autocorrectionDisabled()
                    .accessibilityIdentifier("webdav-password")
                TextField("Name (optional)", text: $name)
                    .accessibilityIdentifier("webdav-name")
            } footer: {
                Text(WebDAVFormText.footer(editing: editing != nil))
            }
            if DemoMode.isEnabled {
                Section { Text(WebDAVFormText.demo).accessibilityIdentifier("webdav-demo-note") }
            }
            if let error = setup.error {
                Section { Text(error).foregroundStyle(Theme.poor).accessibilityIdentifier("webdav-error") }
            }
            Section {
                Button { save(setup) } label: {
                    HStack { Text("Save"); if setup.isWorking { Spacer(); ProgressView() } }
                }
                .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || saving || setup.isWorking || DemoMode.isEnabled)
                .accessibilityIdentifier("webdav-save")
            }
            if let onRemove {
                Section {
                    Button("Remove", role: .destructive) { onRemove(); dismiss() }.disabled(saving)
                        .accessibilityIdentifier("remove-source")
                }
            }
        }
    }

    /// As in `AddWebDAVView`: the field is emptied after the check passes and before anything is saved.
    private func save(_ setup: WebDAVSetup) {
        guard !DemoMode.isEnabled, !saving else { return }
        task?.cancel()
        saving = true
        let (address, name, username, password) = (address, name, username, password)
        task = Task {
            defer { saving = false; committing = false }
            let beforeSaving: @MainActor () async -> Void = {
                committing = true
                await clearPassword()
            }
            if let editing {
                await setup.edit(editing, name: name, username: username, password: password, beforeSaving: beforeSaving)
            } else {
                await setup.add(address: address, name: name, username: username, password: password, beforeSaving: beforeSaving)
            }
        }
    }
}
