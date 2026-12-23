import Foundation
import Network

/// The first messages of a connection, before anything is encrypted.
enum LinkHandshake: Codable, Sendable {
    /// Phone → TV: a paired phone, or one that wants to be.
    case hello(phoneID: String, nonce: Data)
    case pair(phoneID: String, name: String)
    /// TV → phone.
    case welcome(nonce: Data)
    case refused(Refusal)
    case offer(tvID: String, name: String, commitment: Data)
    /// Phone → TV, then TV → phone.
    case half(key: Data, nonce: Data)
    /// TV → phone: Allow was pressed.
    case allowed(proof: Data)

    enum Refusal: String, Codable, Sendable { case unknownPhone, notPairing, denied }
}

/// Length-prefixed messages over one TCP connection, on the main queue.
@MainActor
final class LinkConnection {
    static let handshakeLimit = 4 * 1024
    static let messageLimit = 4 * 1024 * 1024

    let connection: NWConnection
    /// The biggest message taken: small until the other side is known.
    var limit = LinkConnection.handshakeLimit
    var channel: LinkChannel?
    var onMessage: (Data) -> Void = { _ in }
    var onReady: () -> Void = {}
    var onClose: () -> Void = {}
    private var buffer = Data()
    private var closed = false

    init(_ connection: NWConnection) { self.connection = connection }

    convenience init(to endpoint: NWEndpoint) { self.init(NWConnection(to: endpoint, using: Self.parameters)) }

    static var parameters: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 3
        tcp.keepaliveCount = 3
        tcp.noDelay = true
        tcp.connectionTimeout = 8
        return NWParameters(tls: nil, tcp: tcp)
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .ready: self?.onReady()
                case .failed, .cancelled: self?.close()
                default: break
                }
            }
        }
        connection.start(queue: .main)
        receive()
    }

    func close() {
        guard !closed else { return }
        closed = true
        connection.cancel()
        onClose()
    }

    /// Sends what's queued, then closes.
    func finish(_ handshake: LinkHandshake) {
        guard let data = try? JSONEncoder().encode(handshake) else { return close() }
        connection.send(content: Self.framed(data), completion: .contentProcessed { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        })
    }

    func send(_ handshake: LinkHandshake) {
        guard let data = try? JSONEncoder().encode(handshake) else { return }
        write(data)
    }

    /// Encrypted (only once the channel is set).
    func send(_ message: some Encodable) {
        guard channel != nil, let data = try? JSONEncoder().encode(message), let sealed = try? channel?.seal(data) else { return }
        write(sealed)
    }

    private func write(_ data: Data) {
        guard !closed else { return }
        connection.send(content: Self.framed(data), completion: .contentProcessed { [weak self] error in
            if error != nil { MainActor.assumeIsolated { self?.close() } }
        })
    }

    static func framed(_ data: Data) -> Data { withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) } + data }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if let data { self.buffer.append(data) }
                self.takeMessages()
                if complete || error != nil { self.close() } else if !self.closed { self.receive() }
            }
        }
    }

    private func takeMessages() {
        while !closed, buffer.count >= 4 {
            let length = Int(buffer.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            guard length <= limit else { return close() }
            guard buffer.count >= 4 + length else { return }
            var message = Data(buffer.dropFirst(4).prefix(length))
            buffer = Data(buffer.dropFirst(4 + length))
            if channel != nil {
                // Not from the paired device, or tampered with.
                guard let opened = try? channel?.open(message) else { return close() }
                message = opened
            }
            onMessage(message)
        }
    }
}
