import Foundation
import Network
import Observation

/// The phone's side: finds the Apple TV on the home network, pairs with it once, then follows what it plays.
@Observable @MainActor
public final class TVLinkClient {
    public struct FoundTV: Sendable, Identifiable, Equatable {
        public let id: String
        public let name: String
        let endpoint: NWEndpoint

        #if DEBUG
        /// An Apple TV simulator on this Mac (`-demoLinkPort`): macOS keeps simulators from finding each other until the
        /// person at the Mac allows it.
        public static func simulator(id: String, port: UInt16) -> FoundTV {
            FoundTV(id: id, name: "Demo TV", endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? 1))
        }
        #endif
    }

    public enum Pairing: Sendable, Equatable {
        case none
        case connecting(String)
        /// Shown on both screens; waiting for Allow on the TV.
        case code(String, tv: String)
        case failed(String)
        case done(String)
    }

    public private(set) var tvs: [LinkPeer]
    public private(set) var found: [FoundTV] = []
    public private(set) var pairing = Pairing.none
    /// The TV connected now.
    public private(set) var connectedTV: LinkPeer?
    public private(set) var nowPlaying: TVNowPlaying?
    public private(set) var script: TVScript?
    /// When `nowPlaying` arrived, to work out where playback is now.
    public private(set) var receivedAt = Date.distantPast
    /// Looking for TVs isn't allowed (Settings → Privacy → Local Network).
    public private(set) var isBlocked = false

    @ObservationIgnored private let store: LinkPeerStore
    @ObservationIgnored let id: String
    @ObservationIgnored private let name: String
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var link: LinkConnection?
    @ObservationIgnored private var pairLink: LinkConnection?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?

    static let quietLimit = Duration.seconds(15)

    public init(tokens: any TokenStore, name: String) {
        store = LinkPeerStore(tokens: tokens, account: "tvlink.tvs")
        tvs = store.load()
        self.name = name
        if let saved = tokens.read(account: "tvlink.id") {
            id = saved
        } else {
            id = UUID().uuidString
            tokens.write(id, account: "tvlink.id")
        }
    }

    // MARK: Looking

    /// Looks for TVs. The first time, iOS asks for Local Network access.
    public func look() {
        guard browser == nil else { return connectIfFound() }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: TVLink.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let tvs = results.compactMap { result -> FoundTV? in
                guard case let .bonjour(record) = result.metadata, let id = record["id"],
                      case let .service(name, _, _, _) = result.endpoint else { return nil }
                return FoundTV(id: id, name: LinkPeer.clean(name, fallback: "Apple TV"), endpoint: result.endpoint)
            }
            MainActor.assumeIsolated { self?.see(tvs) }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            MainActor.assumeIsolated {
                guard let self, self.browser === browser else { return }
                switch state {
                case .waiting: self.isBlocked = true
                case .ready: self.isBlocked = false
                case .failed: self.browser?.cancel(); self.browser = nil
                default: break
                }
            }
        }
        self.browser = browser
        browser.start(queue: .main)
    }

    /// The app went to the background: everything stops until it's back.
    public func stop() {
        browser?.cancel()
        browser = nil
        found = []
        retry?.cancel()
        link?.close()
        cancelPairing()
    }

    public func see(_ tvs: [FoundTV]) {
        found = tvs.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        connectIfFound()
    }

    // MARK: Following a paired TV

    private func connectIfFound() {
        guard link == nil, let tv = found.first(where: { found in tvs.contains { $0.id == found.id } }),
              let peer = tvs.first(where: { $0.id == tv.id }) else { return }
        let link = LinkConnection(to: tv.endpoint)
        self.link = link
        let nonce = LinkPairing.random(16)
        link.onReady = { [weak self, weak link] in
            guard let self else { return }
            link?.send(.hello(phoneID: self.id, nonce: nonce))
        }
        link.onMessage = { [weak self, weak link] data in
            guard let self, let link else { return }
            self.heard(link)
            if link.channel != nil {
                if let message = try? JSONDecoder().decode(TVMessage.self, from: data) { self.received(message) }
                return
            }
            switch try? JSONDecoder().decode(LinkHandshake.self, from: data) {
            case let .welcome(theirs):
                link.channel = LinkChannel(key: peer.key, phoneNonce: nonce, tvNonce: theirs, role: .phone)
                link.limit = LinkConnection.messageLimit
                self.connectedTV = peer
            default:
                // Refused (removed on the TV, say): kept, since anyone could answer that; it's removed here by hand.
                link.close()
            }
        }
        link.onClose = { [weak self, weak link] in
            guard let self, self.link === link else { return }
            self.link = nil
            self.connectedTV = nil
            self.nowPlaying = nil
            self.script = nil
            self.watchdog?.cancel()
            self.retry?.cancel()
            self.retry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.connectIfFound()
            }
        }
        heard(link)
        link.start()
    }

    /// The TV says something every 5 s: silence means it's gone (asleep, off the network).
    private func heard(_ link: LinkConnection) {
        watchdog?.cancel()
        watchdog = Task { [weak link] in
            try? await Task.sleep(for: Self.quietLimit)
            guard !Task.isCancelled else { return }
            link?.close()
        }
    }

    private func received(_ message: TVMessage) {
        switch message {
        case let .state(now):
            if now?.playID != nowPlaying?.playID { script = nil }
            nowPlaying = now
            receivedAt = Date()
        case let .script(script):
            if script.playID == nowPlaying?.playID { self.script = script }
        }
    }

    public func position(at date: Date = Date()) -> Double {
        nowPlaying?.position(after: date.timeIntervalSince(receivedAt)) ?? 0
    }

    /// Sends a command; the screen follows at once, and the TV's next word corrects it.
    public func send(_ message: PhoneMessage) {
        link?.send(message)
        guard var now = nowPlaying else { return }
        now.position = position()
        switch message {
        case .playPause: now.isPlaying.toggle()
        case let .skip(seconds): now.position = max(0, now.position + seconds)
        case let .seek(seconds): now.position = max(0, seconds)
        case .wantScript: return
        }
        nowPlaying = now
        receivedAt = Date()
    }

    public func remove(_ tv: LinkPeer) {
        tvs.removeAll { $0.id == tv.id }
        store.save(tvs)
        if connectedTV?.id == tv.id { link?.close() }
    }

    // MARK: Pairing

    public func pair(with tv: FoundTV) {
        cancelPairing()
        pairing = .connecting(tv.name)
        let link = LinkConnection(to: tv.endpoint)
        pairLink = link
        let half = LinkPairing.Half()
        var offer: (tvID: String, name: String, commitment: Data)?
        var key: Data?
        link.onReady = { [weak self, weak link] in
            guard let self else { return }
            link?.send(.pair(phoneID: self.id, name: self.name))
        }
        link.onMessage = { [weak self, weak link] data in
            guard let self, let link, self.pairLink === link else { return }
            switch try? JSONDecoder().decode(LinkHandshake.self, from: data) {
            case let .offer(tvID, name, commitment) where offer == nil && tvID == tv.id:
                offer = (tvID, LinkPeer.clean(name, fallback: "Apple TV"), commitment)
                link.send(.half(key: half.publicKey, nonce: half.nonce))
            case let .half(theirs, nonce):
                guard let offer, key == nil, LinkPairing.commitment(publicKey: theirs, nonce: nonce) == offer.commitment,
                      let result = try? LinkPairing.finish(half, theirs: theirs, exchange: LinkPairing.Exchange(
                        tvID: offer.tvID, phoneID: self.id, tvKey: theirs, tvNonce: nonce, phoneKey: half.publicKey, phoneNonce: half.nonce))
                else { return self.pairingFailed("That didn't work. Try again.") }
                key = result.key
                self.pairing = .code(result.code, tv: offer.name)
            case let .allowed(proof):
                guard let offer, let key, LinkPairing.isProof(proof, key: key) else { return self.pairingFailed("That didn't work. Try again.") }
                self.tvs.removeAll { $0.id == offer.tvID }
                self.tvs.append(LinkPeer(id: offer.tvID, name: offer.name, key: key))
                self.store.save(self.tvs)
                self.pairing = .done(offer.name)
                self.pairLink = nil
                link.close()
                self.connectIfFound()
            case .refused(.notPairing):
                self.pairingFailed("On your Apple TV, open Settings, then Phones, then choose Connect a Phone. Then try again.")
            case .refused:
                self.pairingFailed("The TV didn't allow it.")
            default:
                self.pairingFailed("That didn't work. Try again.")
            }
        }
        link.onClose = { [weak self, weak link] in
            guard let self, self.pairLink === link else { return }
            self.pairingFailed("Couldn't reach \(tv.name). Is Putio & Chill open on it?")
        }
        link.start()
    }

    public func cancelPairing() {
        let link = pairLink
        pairLink = nil
        pairing = .none
        link?.close()
    }

    private func pairingFailed(_ message: String) {
        let link = pairLink
        pairLink = nil
        pairing = .failed(message)
        link?.close()
    }
}
