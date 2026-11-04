import AMDBCore
import Foundation
import Observation

/// Signing in to Plex with a PIN: the app shows a 4-character code, the user enters it at plex.tv/link, and once
/// it's claimed the account and every server it reaches are added.
@MainActor @Observable
public final class PlexSignIn {
    /// The code to enter at plex.tv/link while it waits.
    public private(set) var code: String?
    public private(set) var error: String?
    /// True from asking for a code until the sign-in ends.
    public private(set) var isWorking = false
    /// Set once the account is added.
    public private(set) var account: PlexAccount?

    /// Where the code is entered.
    public static let linkURL = URL(string: "https://plex.tv/link")!
    /// Failed checks in a row that are tried again (a network blip); one more ends the sign-in.
    static let toleratedFailures = 3

    @ObservationIgnored private let registry: SourceRegistry
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let timeout: Duration
    /// Demo mode: this code is shown without contacting plex.tv, and nothing is ever claimed.
    @ObservationIgnored private let demoCode: String?
    /// Bumped to make a running sign-in stop quietly.
    @ObservationIgnored private var generation = 0

    public init(registry: SourceRegistry, pollInterval: Duration = .seconds(2), timeout: Duration = .seconds(600),
                demoCode: String? = nil) {
        self.demoCode = demoCode
        self.registry = registry
        self.pollInterval = pollInterval
        self.timeout = timeout
    }

    /// Asks plex.tv for a code, then checks every couple of seconds (up to ten minutes) whether it was entered, and
    /// adds the account and its servers. Returns when signed in, cancelled, expired or failed.
    public func start() async {
        generation += 1
        let generation = generation
        code = nil; error = nil; account = nil
        isWorking = true
        defer { if generation == self.generation { isWorking = false } }
        func stopped() -> Bool { Task.isCancelled || generation != self.generation }
        func isCancel(_ error: any Error) -> Bool {
            error is CancellationError || (error as? URLError)?.code == .cancelled
        }
        if let demoCode {
            code = demoCode
            try? await Task.sleep(for: timeout)
            if !stopped() { expired() }
            return
        }
        let client = registry.makePlexClient(token: nil)
        do {
            let pin = try await client.startPin()
            guard !stopped() else { return }
            code = pin.code
            let deadline = ContinuousClock.now.advanced(by: timeout)
            var failedPolls = 0
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: pollInterval)
                if stopped() { throw CancellationError() }
                let token: String?
                do {
                    token = try await client.checkPin(pin.id)
                    failedPolls = 0
                } catch AppError.http(service: _, status: 404) {
                    // plex.tv forgets a PIN once it expires.
                    if stopped() { throw CancellationError() }
                    expired()
                    return
                } catch {
                    if isCancel(error) || stopped() { throw CancellationError() }
                    failedPolls += 1
                    if failedPolls > Self.toleratedFailures { throw error }
                    continue
                }
                guard let token else { continue }
                if stopped() { throw CancellationError() }
                let signedIn = registry.makePlexClient(token: token)
                let user = try await signedIn.user()
                let servers = try await signedIn.servers()
                // Cancelled meanwhile (the sheet closed, Cancel): nothing is added afterwards.
                if stopped() { throw CancellationError() }
                let account = PlexAccount(username: user.username, uuid: user.uuid)
                await registry.addPlexAccount(account, token: token, servers: servers)
                self.account = account
                code = nil
                return
            }
            if !stopped() { expired() }
        } catch {
            guard generation == self.generation else { return }
            code = nil
            if isCancel(error) || Task.isCancelled { return }
            self.error = "Couldn't sign in to Plex. Try again."
        }
    }

    /// Stops a sign-in that's waiting for its code.
    public func cancel() {
        generation += 1
        code = nil
        isWorking = false
    }

    private func expired() {
        code = nil
        error = "The code expired. Try again."
    }
}
