import AMDBCore
import Foundation
import Observation

/// Adding or editing a WebDAV server: the address is checked with a listing before anything is saved.
@MainActor @Observable
public final class WebDAVSetup {
    public private(set) var error: String?
    public private(set) var isWorking = false
    /// Set once the server is saved.
    public private(set) var saved: WebDAVServer?

    @ObservationIgnored private let registry: SourceRegistry

    public init(registry: SourceRegistry) { self.registry = registry }

    /// What the user sees for a failed check.
    public nonisolated static func message(for error: Error, signedIn: Bool) -> String {
        if let failure = error as? WebDAVAddressError { return failure.localizedDescription }
        if let failure = error as? WebDAVError { return failure.localizedDescription }
        switch error as? AppError {
        case .unauthorized?:
            return signedIn ? "Wrong username or password." : "This server needs a username and password."
        case .http(_, 404)?:
            return "Nothing is at that address. Check the path."
        case .decoding?:
            return "That address answered, but it isn't a WebDAV server."
        default:
            return "Couldn't reach a WebDAV server at that address."
        }
    }

    /// Checks the server, then saves it (and the password) and sets `saved`. An empty password with a username means
    /// the server needs none. `beforeSaving` runs once the check passed, just before anything is saved: the form
    /// empties its password field there (saving the first source can close the screen the form was opened from, and
    /// iOS offers to save a password that's still in a closing field to iCloud Passwords).
    public func add(address: String, name: String, username: String, password: String,
                    beforeSaving: @MainActor () async -> Void = {}) async {
        error = nil; saved = nil
        let server: WebDAVServer
        do {
            server = try WebDAVServer.make(address: address, name: name, username: username)
        } catch {
            self.error = Self.message(for: error, signedIn: false)
            return
        }
        guard await check(server, password: password) else { return }
        await beforeSaving()
        await registry.addWebDAV(server, password: server.username == nil ? nil : password)
        saved = server
    }

    /// Changes a listed server's name, username or password (the address stays). The server is checked again when
    /// its credentials change. A new username with an empty password is checked and saved as one that needs no
    /// password (as when adding); a server whose password is gone needs the password typed. Clearing the username
    /// forgets the password. `beforeSaving` as for `add`.
    public func edit(_ old: WebDAVServer, name: String, username: String, password: String,
                     beforeSaving: @MainActor () async -> Void = {}) async {
        error = nil; saved = nil
        var server = old
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        server.name = trimmedName.isEmpty ? old.address.host() ?? old.name : trimmedName
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        server.username = user.isEmpty ? nil : user
        let changedUser = server.username != old.username
        if server.username != nil, !changedUser, registry.webdavNeedsSignIn.contains(old.id), password.isEmpty {
            error = "Enter the password to sign in again."
            return
        }
        if server.username != nil, !password.isEmpty || changedUser {
            guard await check(server, password: password) else { return }
            await beforeSaving()
            await registry.addWebDAV(server, password: password)
        } else {
            await beforeSaving()
            await registry.editWebDAV(server)
        }
        saved = server
    }

    private func check(_ server: WebDAVServer, password: String) async -> Bool {
        isWorking = true
        defer { isWorking = false }
        let credentials = server.username.map { WebDAVCredentials(username: $0, password: password) }
        do {
            _ = try await registry.makeWebDAVClient(address: server.address, credentials: credentials).list(path: "/")
            return !Task.isCancelled
        } catch is CancellationError {
            return false
        } catch {
            self.error = Self.message(for: error, signedIn: server.username != nil)
            return false
        }
    }
}

/// How many videos each source has in the library.
public enum SourceCounts {
    public static func videos(in entries: [LibraryEntry]) -> [SourceKey: Int] {
        var counts: [SourceKey: Int] = [:]
        for entry in entries { if let key = entry.sourceKey { counts[key, default: 0] += 1 } }
        return counts
    }

    /// "1 video", "12 videos".
    public static func label(_ count: Int) -> String { count == 1 ? "1 video" : "\(count) videos" }
}

/// What a source's row in Sources says went wrong at the last refresh, in plain words.
public enum SourceProblemText {
    /// A WebDAV server's: `unauthorized` is what the row says for a refused sign-in.
    public static func webdav(_ error: AppError, unauthorized: String) -> String {
        switch error {
        case .unauthorized: return unauthorized
        case .decoding: return "This server's folder listing couldn't be read."
        case let .transport(message) where WebDAVError.allCases.contains(where: { $0.errorDescription == message }): return message
        default: return "Can't reach this server"
        }
    }

    /// A Files-app folder's: its own message (`FolderAccessError`), else what to do about it.
    public static func folder(_ error: AppError) -> String {
        if case let .transport(message) = error, !message.isEmpty { return message }
        return FolderAccessError.reconnect
    }
}
