import AMDBCore
import AMDBKit
import SwiftUI

/// Adding a WebDAV server (a NAS, Nextcloud, rclone): its address, an optional sign-in and name. With `editing`, the
/// listed server's name, username and password (its address stays). Not in the demo (a reviewer could otherwise add
/// a real server to it).
///
/// AutoFill must not offer to save the server's password to iCloud Passwords (it's kept in this device's keychain
/// only). iOS offers "Save Password?" when a secure field that still holds text leaves the screen, whatever its
/// content type (seen on the iOS 27 simulator with no content type and with `.oneTimeCode`). So the sign-in fields
/// carry no username/password content types (the password is marked as a one-time code, which AutoFill doesn't
/// suggest saved passwords for), and the password field is empty, on screen, before the form can go away:
/// - Save checks the server with the typed password, then empties the field and waits until that's on screen
///   (`RenderHop`) before anything is saved. Saving the first source signs the app in, which can take away the screen
///   the form was opened from (the signed-out cards in Home and Library) and the sheet with it; the sign-in cards
///   present it from `MainView` too, which stays (`Router.addSource`).
/// - Cancel empties the field the same way before closing.
/// - Save is off while a save is going on; once the check passed and until it's saved, Cancel is off too (a slow
///   check can still be cancelled). While a password is typed, the sheet can't be swiped away.
struct AddWebDAVView: View {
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

    init(editing: WebDAVServer? = nil) {
        self.editing = editing
        _address = State(initialValue: editing?.address.absoluteString ?? "")
        _name = State(initialValue: editing?.name ?? "")
        _username = State(initialValue: editing?.username ?? "")
    }

    private var title: String { editing == nil ? "Add WebDAV Server" : "Edit WebDAV Server" }

    var body: some View {
        NavigationStack {
            Form {
                if let setup { content(setup) }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.sheet)
            .tint(Theme.good)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { task?.cancel(); close() }.disabled(committing)
                }
            }
        }
        .interactiveDismissDisabled(!password.isEmpty || committing)
        .renderHop(hop)
        .onAppear { if setup == nil { setup = WebDAVSetup(registry: app.registry) } }
        .onDisappear { task?.cancel() }
        .onChange(of: setup?.saved) { _, saved in if saved != nil { close() } }
    }

    /// Empties the password field, then closes once that's on screen (see the type's note on AutoFill).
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

    @ViewBuilder private func content(_ setup: WebDAVSetup) -> some View {
        Section {
            TextField("192.168.1.20:5005", text: $address)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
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
                .textContentType(nil).textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("webdav-username")
            SecureField("Password", text: $password)
                .textContentType(.oneTimeCode).textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("webdav-password")
            TextField("Name (optional)", text: $name)
                .accessibilityIdentifier("webdav-name")
        } footer: {
            Text(WebDAVFormText.footer(editing: editing != nil))
        }
        if DemoMode.isEnabled {
            Section { Text(WebDAVFormText.demo).font(.footnote).accessibilityIdentifier("webdav-demo-note") }
        }
        if let error = setup.error {
            Section { Text(error).font(.footnote).foregroundStyle(Theme.poor).accessibilityIdentifier("webdav-error") }
        }
        Section {
            Button { save(setup) } label: {
                HStack { Text("Save"); if setup.isWorking { Spacer(); ProgressView() } }
            }
            .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || saving || setup.isWorking || DemoMode.isEnabled)
            .accessibilityIdentifier("webdav-save")
        }
    }

    /// Checks and saves with the typed password; the field is emptied (and that's on screen) after the check passes
    /// and before anything is saved, so a wrong password stays in the field to fix.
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

