import AMDBCore
import AMDBKit
import SwiftUI

/// Where the library's videos come from: put.io and any Jellyfin servers, in the order they play.
struct MediaServersView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var username: String?
    @State private var removing: JellyfinServer?
    @State private var confirmPutioSignOut = false
    @State private var adding = false
    /// A listed server whose token is gone: Add Jellyfin Server opens with its address.
    @State private var signingInAgain: JellyfinServer?
    @State private var addingPlex = false
    @State private var confirmPlexRemoval = false
    @State private var addingWebDAV = false
    /// A listed WebDAV server being edited (also "Sign in again": its password is missing).
    @State private var editingWebDAV: WebDAVServer?
    @State private var removingWebDAV: WebDAVServer?
    @State private var addingFolder = false
    @State private var removingFolder: FolderRecord?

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
            if !app.registry.folders.isEmpty || app.registry.documentsListed {
                Section {
                    ForEach(app.registry.folders) { folderRow($0, counts: counts) }
                    if app.registry.documentsListed, let name = app.registry.documentsName { documentsRow(name, counts: counts) }
                } header: {
                    Text("Files")
                } footer: {
                    if app.registry.documentsListed { Text("Copy videos into Putio & Chill in the Files app.") }
                }
            }
            Section {
                Button { adding = true } label: {
                    Label("Add Jellyfin Server", systemImage: "plus.circle.fill")
                }
                .accessibilityIdentifier("add-jellyfin-server")
                if app.registry.plexAccount == nil {
                    Button { addingPlex = true } label: {
                        Label("Add Plex Account", systemImage: "plus.circle.fill")
                    }
                    .accessibilityIdentifier("add-plex-account")
                }
                Button { addingWebDAV = true } label: {
                    Label("Add WebDAV Server", systemImage: "plus.circle.fill")
                }
                .accessibilityIdentifier("add-webdav-server")
            }
            Section {
                Button { addingFolder = true } label: {
                    Label("Add Folder", systemImage: "folder.badge.plus")
                }
                .accessibilityIdentifier("add-folder")
            } footer: {
                Text(FolderText.hint)
            }
        }
        .addFolderFlow(isPresented: $addingFolder)
        .sheet(isPresented: $addingWebDAV) { AddWebDAVView() }
        .sheet(item: $editingWebDAV) { AddWebDAVView(editing: $0) }
        .confirmationDialog(removingWebDAV.map { "Remove \($0.name)?" } ?? "", isPresented: Binding(get: { removingWebDAV != nil }, set: { if !$0 { removingWebDAV = nil } }),
                            titleVisibility: .visible, presenting: removingWebDAV) { server in
            Button("Remove", role: .destructive) { Task { await app.registry.removeWebDAV(id: server.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(Self.removalMessage)
        }
        .confirmationDialog(removingFolder.map { "Remove \($0.name)?" } ?? "", isPresented: Binding(get: { removingFolder != nil }, set: { if !$0 { removingFolder = nil } }),
                            titleVisibility: .visible, presenting: removingFolder) { folder in
            Button("Remove", role: .destructive) { Task { await app.registry.removeFolder(id: folder.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(Self.removalMessage)
        }
        .task(id: app.putio != nil) { username = try? await app.putio?.accountInfo().username }
        .sheet(isPresented: $adding) { AddJellyfinView() }
        .sheet(item: $signingInAgain) { AddJellyfinView(address: $0.address.absoluteString) }
        .sheet(isPresented: $addingPlex) { AddPlexView() }
        .alert("Remove your Plex account?", isPresented: $confirmPlexRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { Task { await app.registry.removePlexAccount() } }
        } message: {
            Text("Its servers' videos leave your library. You can add it again later.")
        }
        .confirmationDialog(removing.map { "Remove \($0.name)?" } ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { server in
            Button("Remove", role: .destructive) { Task { await app.registry.remove(serverID: server.serverID) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its videos leave your library. You can add it again later.")
        }
        .alert("Sign out of put.io?", isPresented: $confirmPutioSignOut) {
            Button("Cancel", role: .cancel) {}
            Button("Sign Out", role: .destructive) {
                app.signOutOfPutio()
                username = nil
                router.popToRoot(.library)
            }
        } message: {
            Text("You can keep browsing without an account. Your downloads stay on this device for when you sign in again.")
        }
    }

    // MARK: Rows

    @ViewBuilder private var putioRow: some View {
        if app.putio != nil {
            row(symbol: "icloud.fill", color: .purple, title: "put.io", detail: username.map { "Signed in as \($0)" } ?? "Signed in",
                problem: app.library.sourceErrors[.putio].map(Self.problem))
                .swipeActions {
                    Button("Sign Out", role: .destructive) { confirmPutioSignOut = true }
                }
                .contextMenu {
                    Button("Sign Out", role: .destructive) { confirmPutioSignOut = true }
                }
        } else {
            PutioSignInButton {
                row(symbol: "icloud.fill", color: .purple, title: "put.io", detail: "Not signed in. Tap to sign in.", problem: nil)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sources-putio")
        }
    }

    @ViewBuilder private func serverRow(_ server: JellyfinServer) -> some View {
        if app.registry.jellyfinNeedsSignIn.contains(server.serverID) {
            Button { signingInAgain = server } label: {
                row(symbol: "play.rectangle.on.rectangle.fill", color: .indigo, title: server.name,
                    detail: "\(server.userName) · \(server.address.host() ?? server.address.absoluteString)",
                    problem: "Sign in again")
            }
            .buttonStyle(.plain)
            .swipeActions {
                Button("Remove", role: .destructive) { removing = server }
            }
            .accessibilityHint("Opens Add Jellyfin Server with this server's address")
            .accessibilityIdentifier("source-\(server.serverID)")
        } else {
            connectedServerRow(server)
        }
    }

    static let removalMessage = "Its videos leave your library. Files stay where they are."

    private func webdavRow(_ server: WebDAVServer, counts: [SourceKey: Int]) -> some View {
        let needsSignIn = app.registry.webdavNeedsSignIn.contains(server.id)
        let host = (server.address.host() ?? server.address.absoluteString) + (server.address.port.map { ":\($0)" } ?? "")
        let detail = server.username.map { "\($0) · \(host)" } ?? host
        return Button { editingWebDAV = server } label: {
            row(symbol: "externaldrive.connected.to.line.below.fill", color: .teal, title: server.name,
                detail: detail + countText(counts[.webdav(id: server.id)]),
                problem: needsSignIn ? "Sign in again" : app.library.sourceErrors[.webdav(id: server.id)].map(Self.webdavProblem))
        }
        .buttonStyle(.plain)
        .swipeActions { Button("Remove", role: .destructive) { removingWebDAV = server } }
        .contextMenu { Button("Remove", role: .destructive) { removingWebDAV = server } }
        .accessibilityHint(needsSignIn ? "Opens Edit WebDAV Server to enter the password" : "Opens Edit WebDAV Server")
        .accessibilityIdentifier("source-\(server.id)")
    }

    private func folderRow(_ folder: FolderRecord, counts: [SourceKey: Int]) -> some View {
        row(symbol: "folder.fill", color: .blue, title: folder.name, detail: countText(counts[.folder(id: folder.id)], leading: false),
            problem: app.library.sourceErrors[.folder(id: folder.id)].map(Self.folderProblem))
            .swipeActions { Button("Remove", role: .destructive) { removingFolder = folder } }
            .contextMenu { Button("Remove", role: .destructive) { removingFolder = folder } }
            .accessibilityIdentifier("source-\(folder.id)")
    }

    /// The app's own Documents folder: no Remove (it's always there).
    private func documentsRow(_ name: String, counts: [SourceKey: Int]) -> some View {
        row(symbol: "iphone", color: .gray, title: name, detail: countText(counts[.folder(id: FolderSource.documentsID)], leading: false),
            problem: app.library.sourceErrors[.folder(id: FolderSource.documentsID)].map(Self.folderProblem))
            .accessibilityIdentifier("source-documents")
    }

    private func countText(_ count: Int?, leading: Bool = true) -> String {
        let label = SourceCounts.label(count ?? 0)
        return leading ? " · \(label)" : label
    }

    private func connectedServerRow(_ server: JellyfinServer) -> some View {
        row(symbol: "play.rectangle.on.rectangle.fill", color: .indigo, title: server.name,
            detail: "\(server.userName) · \(server.address.host() ?? server.address.absoluteString)\(server.address.port.map { ":\($0)" } ?? "")",
            problem: app.library.sourceErrors[.jellyfin(serverID: server.serverID)].map(Self.problem))
            .swipeActions {
                Button("Remove", role: .destructive) { removing = server }
            }
            .contextMenu {
                Button("Remove", role: .destructive) { removing = server }
            }
            .accessibilityIdentifier("source-\(server.serverID)")
    }

    /// Signed in; or, when the account's token is gone from this device, "Sign in again" (the Add Plex Account flow).
    @ViewBuilder private func plexAccountRow(_ account: PlexAccount) -> some View {
        if app.registry.plexNeedsSignIn {
            Button { addingPlex = true } label: {
                row(symbol: "play.circle.fill", color: .orange, title: "Plex", detail: account.username,
                    problem: "Sign in again")
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows a code to enter at plex.tv/link")
            .accessibilityIdentifier("sources-plex-account")
        } else {
            row(symbol: "play.circle.fill", color: .orange, title: "Plex", detail: "Signed in as \(account.username)", problem: nil)
                .accessibilityIdentifier("sources-plex-account")
        }
    }

    private func plexRow(_ server: PlexServerRecord) -> some View {
        HStack(spacing: 8) {
            row(symbol: "play.rectangle.on.rectangle.fill", color: .orange, title: server.name,
                detail: PlexServerText.connection(server),
                problem: server.isHidden ? nil : app.library.sourceErrors[.plex(serverID: server.serverID)].map(Self.problem))
            Toggle("Show in Library", isOn: Binding(get: { !server.isHidden },
                                                    set: { show in Task { await app.registry.setHidden(!show, serverID: server.serverID) } }))
                .labelsHidden()
                .accessibilityLabel("Show \(server.name) in Library")
                .accessibilityHint(PlexServerText.hiddenServersNote)
        }
        .accessibilityIdentifier("plex-server-\(server.serverID)")
    }

    private func row(symbol: String, color: Color, title: String, detail: String, problem: String?) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let problem { Text(problem).font(.caption).foregroundStyle(Theme.poor) }
            }
            Spacer(minLength: 8)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    /// What went wrong, in plain words.
    private static func webdavProblem(_ error: AppError) -> String {
        SourceProblemText.webdav(error, unauthorized: "Wrong username or password. Tap to change it.")
    }

    private static func folderProblem(_ error: AppError) -> String { SourceProblemText.folder(error) }

    private static func problem(_ error: AppError) -> String {
        switch error {
        case .unauthorized: "Sign in again: add this server once more."
        default: "Can't reach this server"
        }
    }
}
