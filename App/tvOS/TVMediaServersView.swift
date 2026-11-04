import AMDBCore
import AMDBKit
import SwiftUI

/// Where the library's videos come from: put.io and any Jellyfin servers, in the order they play.
struct TVMediaServersView: View {
    @Environment(AppModel.self) private var app
    @Environment(TVRouter.self) private var router
    @State private var username: String?
    @State private var removing: JellyfinServer?
    @State private var confirmPutioSignOut = false
    @State private var confirmPlexRemoval = false
    @State private var removingWebDAV: WebDAVServer?

    var body: some View {
        // Videos per source, counted once for the whole list.
        let counts = SourceCounts.videos(in: app.library.entries)
        List {
            Section {
                putioRow
                ForEach(app.registry.servers, id: \.serverID) { server in
                    serverRow(server)
                }
            } footer: {
                Text("Titles in more than one library play from the one you watched last.")
            }
            if let account = app.registry.plexAccount {
                Section {
                    plexAccountRow(account)
                    ForEach(app.registry.plexServers, id: \.serverID) { plexRow($0) }
                    Button("Remove Account", role: .destructive) { confirmPlexRemoval = true }
                        .accessibilityIdentifier("plex-remove-account")
                } header: {
                    Text("Plex")
                } footer: {
                    if !app.registry.plexServers.isEmpty { Text(PlexServerText.hiddenServersNote) }
                }
            }
            if !app.registry.webdavServers.isEmpty {
                Section {
                    ForEach(app.registry.webdavServers) { webdavRow($0, counts: counts) }
                } header: {
                    Text("WebDAV")
                }
            }
            Section {
                NavigationLink {
                    TVAddJellyfinView().navigationTitle("Add Jellyfin Server")
                } label: {
                    Label("Add Jellyfin Server", systemImage: "plus.circle.fill")
                }
                .accessibilityIdentifier("add-jellyfin-server")
                if app.registry.plexAccount == nil {
                    NavigationLink {
                        TVAddPlexView()
                    } label: {
                        Label("Add Plex Account", systemImage: "plus.circle.fill")
                    }
                    .accessibilityIdentifier("add-plex-account")
                }
                NavigationLink {
                    TVAddWebDAVView()
                } label: {
                    Label("Add WebDAV Server", systemImage: "plus.circle.fill")
                }
                .accessibilityIdentifier("add-webdav-server")
            }
        }
        .task(id: app.putio != nil) { username = try? await app.putio?.accountInfo().username }
        .alert(removing.map { "Remove \($0.name)?" } ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { server in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { Task { await app.registry.remove(serverID: server.serverID) } }
        } message: { _ in
            Text("Its videos leave your library. You can add it again later.")
        }
        .alert(removingWebDAV.map { "Remove \($0.name)?" } ?? "", isPresented: Binding(get: { removingWebDAV != nil }, set: { if !$0 { removingWebDAV = nil } }),
               presenting: removingWebDAV) { server in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { Task { await app.registry.removeWebDAV(id: server.id) } }
        } message: { _ in
            Text("Its videos leave your library. Files stay where they are.")
        }
        .alert("Remove your Plex account?", isPresented: $confirmPlexRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { Task { await app.registry.removePlexAccount() } }
        } message: {
            Text("Its servers' videos leave your library. You can add it again later.")
        }
        .alert("Sign out of put.io?", isPresented: $confirmPutioSignOut) {
            Button("Cancel", role: .cancel) {}
            Button("Sign Out", role: .destructive) {
                app.signOutOfPutio()
                username = nil
            }
        } message: {
            Text("You can keep browsing without an account. Sign in again with a code from put.io/link.")
        }
    }

    // MARK: Rows

    @ViewBuilder private var putioRow: some View {
        if app.putio != nil {
            // Select opens the account: who, and Sign Out.
            NavigationLink {
                TVPutioAccountPage(username: username, onSignOut: { confirmPutioSignOut = true })
                    .modifier(TVBackGoesUp())
                    .tvPageBackground()
                    .navigationTitle("put.io")
            } label: {
                row(symbol: "icloud.fill", color: .purple, title: "put.io", detail: username.map { "Signed in as \($0)" } ?? "Signed in",
                    problem: app.library.sourceErrors[.putio].map(Self.problem))
            }
            .accessibilityIdentifier("sources-putio")
        } else {
            Button { router.showSignIn = true } label: {
                row(symbol: "icloud.fill", color: .purple, title: "put.io", detail: "Not signed in. Select to sign in.", problem: nil)
            }
            .accessibilityIdentifier("sources-putio")
        }
    }

    @ViewBuilder private func serverRow(_ server: JellyfinServer) -> some View {
        if app.registry.jellyfinNeedsSignIn.contains(server.serverID) {
            NavigationLink {
                TVAddJellyfinView(address: server.address.absoluteString).navigationTitle("Add Jellyfin Server")
            } label: {
                row(symbol: "play.rectangle.on.rectangle.fill", color: .indigo, title: server.name,
                    detail: "\(server.userName) · \(TVServerPage.address(server))", problem: "Sign in again")
            }
            .accessibilityHint("Opens Add Jellyfin Server with this server's address")
            .accessibilityIdentifier("source-\(server.serverID)")
        } else {
            connectedServerRow(server)
        }
    }

    /// Select opens the server: edit its name or sign-in, or Remove (asks first).
    private func webdavRow(_ server: WebDAVServer, counts: [SourceKey: Int]) -> some View {
        let needsSignIn = app.registry.webdavNeedsSignIn.contains(server.id)
        let host = (server.address.host() ?? server.address.absoluteString) + (server.address.port.map { ":\($0)" } ?? "")
        let count = SourceCounts.label(counts[.webdav(id: server.id)] ?? 0)
        let detail = (server.username.map { "\($0) · \(host)" } ?? host) + " · " + count
        let error = app.library.sourceErrors[.webdav(id: server.id)]
        let problem: String? = needsSignIn ? "Sign in again" : error.map { SourceProblemText.webdav($0, unauthorized: "Wrong username or password") }
        return NavigationLink {
            TVAddWebDAVView(editing: server, onRemove: { removingWebDAV = server })
        } label: {
            row(symbol: "externaldrive.connected.to.line.below.fill", color: .teal, title: server.name, detail: detail, problem: problem)
        }
        .accessibilityHint(needsSignIn ? "Opens Edit WebDAV Server to enter the password" : "Opens Edit WebDAV Server")
        .accessibilityIdentifier("source-\(server.id)")
    }

    private func connectedServerRow(_ server: JellyfinServer) -> some View {
        NavigationLink {
            TVServerPage(server: server, onRemove: { removing = server })
                .modifier(TVBackGoesUp())
                .tvPageBackground()
                .navigationTitle(server.name)
        } label: {
            row(symbol: "play.rectangle.on.rectangle.fill", color: .indigo, title: server.name,
                detail: "\(server.userName) · \(TVServerPage.address(server))",
                problem: app.library.sourceErrors[.jellyfin(serverID: server.serverID)].map(Self.problem))
        }
        .accessibilityIdentifier("source-\(server.serverID)")
    }

    /// Signed in; or, when the account's token is gone from this device, "Sign in again" (the Add Plex Account flow).
    @ViewBuilder private func plexAccountRow(_ account: PlexAccount) -> some View {
        if app.registry.plexNeedsSignIn {
            NavigationLink {
                TVAddPlexView()
            } label: {
                row(symbol: "play.circle.fill", color: .orange, title: "Plex", detail: account.username, problem: "Sign in again")
            }
            .accessibilityHint("Shows a code to enter at plex.tv/link")
            .accessibilityIdentifier("sources-plex-account")
        } else {
            row(symbol: "play.circle.fill", color: .orange, title: "Plex", detail: "Signed in as \(account.username)", problem: nil)
        }
    }

    /// Select toggles whether the server is a source: hidden ones stay listed.
    private func plexRow(_ server: PlexServerRecord) -> some View {
        Toggle(isOn: Binding(get: { !server.isHidden },
                             set: { show in Task { await app.registry.setHidden(!show, serverID: server.serverID) } })) {
            row(symbol: "play.rectangle.on.rectangle.fill", color: .orange, title: server.name,
                detail: PlexServerText.connection(server),
                problem: server.isHidden ? nil : app.library.sourceErrors[.plex(serverID: server.serverID)].map(Self.problem))
        }
        // The row's own text (name, connection, problem) stays the label; the hint says what the switch does.
        .accessibilityHint("Shows \(server.name) in your library. \(PlexServerText.hiddenServersNote)")
        .accessibilityIdentifier("plex-server-\(server.serverID)")
    }

    private func row(symbol: String, color: Color, title: String, detail: String, problem: String?) -> some View {
        HStack(spacing: 24) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 54, height: 54)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text(detail).font(.system(size: 24)).foregroundStyle(.secondary).lineLimit(1)
                if let problem { Text(problem).font(.system(size: 24)).foregroundStyle(Theme.poor) }
            }
            Spacer(minLength: 12)
        }
    }

    /// What went wrong, in plain words.
    static func problem(_ error: AppError) -> String {
        switch error {
        case .unauthorized: "Sign in again: add this server once more."
        default: "Can't reach this server"
        }
    }
}

/// A Jellyfin server: who is signed in and where, and Remove (asks first).
private struct TVServerPage: View {
    let server: JellyfinServer
    let onRemove: () -> Void
    @Environment(\.dismiss) private var dismiss

    static func address(_ server: JellyfinServer) -> String {
        "\(server.address.host() ?? server.address.absoluteString)\(server.address.port.map { ":\($0)" } ?? "")"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Server", value: server.name)
                LabeledContent("Signed in as", value: server.userName)
                LabeledContent("Address", value: Self.address(server))
            }
            Section {
                Button("Remove", role: .destructive) { onRemove(); dismiss() }
                    .accessibilityIdentifier("remove-source")
            }
        }
        .frame(maxWidth: 1300)
        .frame(maxWidth: .infinity)
    }
}

/// The put.io account: who is signed in, and Sign Out (asks first).
private struct TVPutioAccountPage: View {
    let username: String?
    let onSignOut: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                LabeledContent("Signed in as", value: username ?? "put.io")
            }
            Section {
                Button("Sign Out", role: .destructive) { onSignOut(); dismiss() }
            }
        }
        .frame(maxWidth: 1300)
        .frame(maxWidth: .infinity)
    }
}
