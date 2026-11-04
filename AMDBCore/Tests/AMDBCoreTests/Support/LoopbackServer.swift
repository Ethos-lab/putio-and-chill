import Foundation
import Network

/// A tiny HTTP/1.1 server on 127.0.0.1 (a free port) for tests that need a real URLSession: each request's head is
/// recorded and answered by `respond` (path → status, headers), with an empty body, then the connection closes.
final class LoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "loopback-server")
    private let lock = NSLock()
    private var heads: [String] = []
    private let respond: @Sendable (String) -> (Int, [String: String])

    init(respond: @escaping @Sendable (String) -> (Int, [String: String])) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.respond = respond
    }

    /// Request heads received so far (request line and headers).
    var requests: [String] { lock.withLock { heads } }

    /// Starts listening; the port it got.
    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, any Error>) in
            let once = Once()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: if once.take() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case let .failed(error): if once.take() { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            let buffer = buffer + (data ?? Data())
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if isComplete || error != nil { connection.cancel() } else { self.read(connection, buffer) }
                return
            }
            let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            self.lock.withLock { self.heads.append(head) }
            let path = head.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let (status, headers) = self.respond(path)
            var text = "HTTP/1.1 \(status) X\r\nContent-Length: 0\r\nConnection: close\r\n"
            for (name, value) in headers { text += "\(name): \(value)\r\n" }
            text += "\r\n"
            connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func take() -> Bool { lock.withLock { defer { done = true }; return !done } }
}
