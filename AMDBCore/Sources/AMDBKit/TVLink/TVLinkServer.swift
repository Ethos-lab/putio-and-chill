import Foundation
import Network
import Observation

public enum TVLink {
    public static let serviceType = "_putiochill._tcp"
}

/// The Apple TV's side: found by paired phones on the home network, tells them what plays and takes their commands.
@Observable @MainActor
public final class TVLinkServer {
    public struct Request: Sendable, Equatable {
        public let name: String
        /// Also on the phone's screen: the same one means it's that phone.
        public let code: String
    }

    static let maxConnections = 8

    public private(set) var phones: [LinkPeer]
    public private(set) var connected: Set<String> = []
    /// New phones are only listened to while the TV's Connect a Phone page is open.
    public var isPairing = false { didSet { if !isPairing { deny() } } }
    /// A phone waiting for Allow.
    public private(set) var request: Request?

    @ObservationIgnored public var onCommand: (PhoneMessage) -> Void = { _ in }
    @ObservationIgnored public var onConnected: () -> Void = {}

    @ObservationIgnored private let store: LinkPeerStore
    @ObservationIgnored let id: String
    @ObservationIgnored private let name: String
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var clients: [ObjectIdentifier: Client] = [:]
    @ObservationIgnored private var asking: (client: Client, peer: LinkPeer)?

    private final class Client {
        let link: LinkConnection
        var phoneID: String?
        var pairing: (half: LinkPairing.Half, phoneID: String, name: String)?
        init(_ link: LinkConnection) { self.link = link }
    }

    public init(tokens: any TokenStore, name: String) {
        store = LinkPeerStore(tokens: tokens, account: "tvlink.phones")
        phones = store.load()
        self.name = name
        if let saved = tokens.read(account: "tvlink.id") {
            id = saved
        } else {
            id = UUID().uuidString
            tokens.write(id, account: "tvlink.id")
        }
    }

    /// `port`: a fixed one, for the demo between two simulators.
    public func start(advertise: Bool = true, port: UInt16? = nil) {
        guard listener == nil,
              let listener = try? NWListener(using: LinkConnection.parameters, on: port.flatMap(NWEndpoint.Port.init) ?? .any) else { return }
        if advertise {
            var record = NWTXTRecord()
            record["id"] = id
            listener.service = NWListener.Service(name: name, type: TVLink.serviceType, txtRecord: record)
        }
        listener.newConnectionHandler = { [weak self] connection in MainActor.assumeIsolated { self?.accept(connection) } }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            MainActor.assumeIsolated {
                // The network went away: started again when the app next comes to the front.
                if case .failed = state, let self, self.listener === listener { self.stop() }
            }
        }
        self.listener = listener
        listener.start(queue: .main)
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        for client in clients.values { client.link.close() }
    }

    var port: NWEndpoint.Port? { listener?.port }

    // MARK: To the phones

    public func send(_ message: TVMessage) {
        for client in clients.values where client.phoneID != nil { client.link.send(message) }
    }

    public func allow() {
        guard let asking else { return }
        self.asking = nil
        request = nil
        phones.removeAll { $0.id == asking.peer.id }
        phones.append(asking.peer)
        store.save(phones)
        asking.client.link.finish(.allowed(proof: LinkPairing.proof(key: asking.peer.key)))
    }

    public func deny() {
        guard let asking else { return }
        self.asking = nil
        request = nil
        asking.client.link.finish(.refused(.denied))
    }

    public func remove(_ phone: LinkPeer) {
        phones.removeAll { $0.id == phone.id }
        store.save(phones)
        for client in clients.values where client.phoneID == phone.id { client.link.close() }
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        guard clients.count < Self.maxConnections else { return connection.cancel() }
        let link = LinkConnection(connection)
        let client = Client(link)
        let key = ObjectIdentifier(client)
        clients[key] = client
        link.onMessage = { [weak self, weak client] data in
            guard let self, let client else { return }
            self.received(data, from: client)
        }
        link.onClose = { [weak self] in self?.gone(key) }
        link.start()
        // Someone who connects and says nothing useful doesn't keep a place.
        Task { [weak client] in
            try? await Task.sleep(for: .seconds(10))
            if let client, client.phoneID == nil, client.pairing == nil { client.link.close() }
        }
    }

    private func gone(_ key: ObjectIdentifier) {
        guard let client = clients.removeValue(forKey: key) else { return }
        if asking?.client === client { asking = nil; request = nil }
        connected = Set(clients.values.compactMap(\.phoneID))
    }

    private func received(_ data: Data, from client: Client) {
        if client.phoneID != nil {
            if let message = try? JSONDecoder().decode(PhoneMessage.self, from: data) { onCommand(message) }
            return
        }
        guard let handshake = try? JSONDecoder().decode(LinkHandshake.self, from: data) else { return client.link.close() }
        switch handshake {
        case let .hello(phoneID, nonce):
            guard let phone = phones.first(where: { $0.id == phoneID }) else { return client.link.finish(.refused(.unknownPhone)) }
            let mine = LinkPairing.random(16)
            client.link.send(.welcome(nonce: mine))
            client.link.channel = LinkChannel(key: phone.key, phoneNonce: nonce, tvNonce: mine, role: .tv)
            client.phoneID = phoneID
            connected.insert(phoneID)
            onConnected()
        case let .pair(phoneID, name):
            guard isPairing, asking == nil, client.pairing == nil else { return client.link.finish(.refused(.notPairing)) }
            let half = LinkPairing.Half()
            client.pairing = (half, phoneID, LinkPeer.clean(name, fallback: "iPhone"))
            client.link.send(.offer(tvID: id, name: self.name, commitment: half.commitment))
        case let .half(theirs, nonce):
            guard isPairing, asking == nil, let pairing = client.pairing else { return client.link.finish(.refused(.notPairing)) }
            let exchange = LinkPairing.Exchange(tvID: id, phoneID: pairing.phoneID, tvKey: pairing.half.publicKey, tvNonce: pairing.half.nonce,
                                                phoneKey: theirs, phoneNonce: nonce)
            guard let result = try? LinkPairing.finish(pairing.half, theirs: theirs, exchange: exchange) else { return client.link.close() }
            client.link.send(.half(key: pairing.half.publicKey, nonce: pairing.half.nonce))
            asking = (client, LinkPeer(id: pairing.phoneID, name: pairing.name, key: result.key))
            request = Request(name: pairing.name, code: result.code)
        default:
            client.link.close()
        }
    }
}
