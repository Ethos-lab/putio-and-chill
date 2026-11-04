import AMDBCore
import Foundation
import Observation

/// Why a typed server address can't be used.
public enum JellyfinAddressError: Error, LocalizedError, Equatable {
    case invalid
    case insecureRemote

    public var errorDescription: String? {
        switch self {
        case .invalid: "Enter the server's address, like 192.168.1.20:8096 or https://jellyfin.example.com."
        case .insecureRemote: "Use https:// for servers outside your home network."
        }
    }
}

/// Connecting a Jellyfin server: check the address, then sign in with a password or Quick Connect.
@MainActor @Observable
public final class JellyfinSignIn {
    public private(set) var serverName: String?
    public private(set) var quickConnectAvailable = false
    /// The Quick Connect code to approve on another device.
    public private(set) var code: String?
    public private(set) var error: String?
    public private(set) var isWorking = false
    /// Set once the server is connected.
    public private(set) var addedServer: JellyfinServer?

    @ObservationIgnored private let registry: SourceRegistry
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let timeout: Duration
    @ObservationIgnored private var address: URL?
    @ObservationIgnored private var info: JellyfinServerInfo?
    /// Bumped to make a running Quick Connect stop quietly.
    @ObservationIgnored private var quickConnectGeneration = 0

    public init(registry: SourceRegistry, pollInterval: Duration = .seconds(3), timeout: Duration = .seconds(300)) {
        self.registry = registry
        self.pollInterval = pollInterval
        self.timeout = timeout
    }

    // MARK: Address

    /// Turns what the user typed into the server's URL (see `ServerAddress.normalize`).
    public nonisolated static func normalize(_ input: String) throws -> URL {
        do {
            return try ServerAddress.normalize(input)
        } catch .invalid {
            throw JellyfinAddressError.invalid
        } catch .insecureRemote {
            throw JellyfinAddressError.insecureRemote
        }
    }

    // MARK: Steps

    /// Reads the server's name and whether Quick Connect is on.
    public func check(address typed: String) async {
        // A new address ends any Quick Connect still waiting for the old one.
        quickConnectGeneration += 1
        serverName = nil; quickConnectAvailable = false; code = nil; error = nil; addedServer = nil
        address = nil; info = nil
        isWorking = true
        defer { isWorking = false }
        do {
            let url = try Self.normalize(typed)
            let client = registry.makeClient(address: url, token: nil)
            let info = try await client.publicInfo()
            address = url
            self.info = info
            serverName = info.serverName
            quickConnectAvailable = (try? await client.quickConnectEnabled()) ?? false
        } catch let failure as JellyfinAddressError {
            error = failure.localizedDescription
        } catch {
            self.error = "Couldn't reach a Jellyfin server at that address."
        }
    }

    public func signIn(username: String, password: String) async {
        guard let address else { return }
        error = nil
        isWorking = true
        defer { isWorking = false }
        do {
            let session = try await registry.makeClient(address: address, token: nil).signIn(username: username, password: password)
            // Cancelled meanwhile (the sheet closed, Cancel): the server isn't added afterwards.
            guard !Task.isCancelled else { return }
            await finish(session)
        } catch is CancellationError {
            return
        } catch AppError.unauthorized {
            error = "Wrong username or password."
        } catch {
            self.error = "Couldn't sign in. Check the address and try again."
        }
    }

    /// Asks for a Quick Connect code, then waits (every few seconds, up to five minutes) for it to be approved on
    /// another device and signs in. Returns when connected, cancelled, timed out or failed.
    public func startQuickConnect() async {
        guard let address else { return }
        error = nil; code = nil
        quickConnectGeneration += 1
        let generation = quickConnectGeneration
        let client = registry.makeClient(address: address, token: nil)
        func stopped() -> Bool { Task.isCancelled || generation != quickConnectGeneration }
        func isCancel(_ error: Error) -> Bool {
            error is CancellationError || (error as? URLError)?.code == .cancelled
        }
        do {
            let quick = try await client.startQuickConnect()
            guard !stopped() else { return }
            code = quick.code
            let deadline = ContinuousClock.now.advanced(by: timeout)
            var failedPolls = 0
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: pollInterval)
                if stopped() { throw CancellationError() }
                do {
                    let approved = try await client.quickConnectApproved(secret: quick.secret)
                    failedPolls = 0
                    if approved {
                        isWorking = true
                        defer { isWorking = false }
                        await finish(try await client.signIn(quickConnectSecret: quick.secret))
                        code = nil
                        return
                    }
                } catch {
                    if isCancel(error) || stopped() { throw CancellationError() }
                    // A network blip: try again, and give up only after three in a row.
                    failedPolls += 1
                    if failedPolls >= 3 { throw error }
                }
            }
            if generation == quickConnectGeneration { code = nil; self.error = "The code wasn't approved in time. Try again." }
        } catch {
            guard generation == quickConnectGeneration else { return }
            code = nil
            if isCancel(error) || Task.isCancelled { return }
            self.error = "Quick Connect didn't work. Try again or sign in with your password."
        }
    }

    private func finish(_ session: JellyfinSession) async {
        guard let address, !Task.isCancelled else { return }
        let serverID = session.serverID.isEmpty ? (info?.id ?? "") : session.serverID
        guard !serverID.isEmpty else { error = "That server didn't identify itself."; return }
        let server = JellyfinServer(serverID: serverID, name: serverName ?? "Jellyfin", address: address,
                                    userID: session.userID, userName: session.userName)
        await registry.add(server: server, token: session.token)
        addedServer = server
    }
}
