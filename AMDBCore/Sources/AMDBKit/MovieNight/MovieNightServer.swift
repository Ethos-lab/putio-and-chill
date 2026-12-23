import Foundation
import Network
import os

/// The small web server the TV runs while Movie Night is open: whole requests go to one handler, which answers from
/// memory. Bodies up to 4 KB, one request per connection, 10 s each, and only so many at once. It reads no files.
/// Accepting incoming connections needs no Local Network permission (Apple TN3179).
public final class MovieNightServer: @unchecked Sendable {
    public struct Request: Sendable {
        public let method: String
        /// Without the query.
        public let path: String
        /// Names in lower case.
        public let headers: [String: String]
        public let body: Data
    }

    public struct Response: Sendable {
        public var status = 200
        public var type = "application/json"
        public var body = Data()
        public var headers: [String: String] = [:]

        public init(status: Int = 200, type: String = "application/json", body: Data = Data(), headers: [String: String] = [:]) {
            self.status = status; self.type = type; self.body = body; self.headers = headers
        }
    }

    public typealias Handler = @Sendable (Request) async -> Response

    static let maxHead = 16 * 1024
    static let maxBody = 4 * 1024
    static let maxConnections = 60
    static let timeout: TimeInterval = 10

    private let handler: Handler
    private let queue = DispatchQueue(label: "app.amdb.movie-night")
    // On `queue`.
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    public init(handler: @escaping Handler) { self.handler = handler }

    /// Listens on the first of `ports` that's free, else on any; returns the port.
    public func start(ports: [UInt16]) async throws -> UInt16 {
        for port in ports {
            if let port = NWEndpoint.Port(rawValue: port), let open = try? await listen(on: port) { return open }
        }
        return try await listen(on: .any)
    }

    private func listen(on port: NWEndpoint.Port) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: port)
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        let opened: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = OSAllocatedUnfairLock(initialState: false)
            listener.stateUpdateHandler = { [weak listener] state in
                let result: Result<UInt16, Error>? = switch state {
                case .ready: listener?.port.map { .success($0.rawValue) } ?? .failure(NWError.posix(.EADDRNOTAVAIL))
                case let .failed(error), let .waiting(error): .failure(error)
                case .cancelled: .failure(CancellationError())
                default: nil
                }
                guard let result, once.withLock({ done in defer { done = true }; return !done }) else { return }
                if case .failure = result { listener?.cancel() }
                continuation.resume(with: result)
            }
            listener.start(queue: queue)
        }
        queue.sync {
            self.listener?.cancel()
            self.listener = listener
        }
        return opened
    }

    public func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            for connection in connections.values { connection.cancel() }
            connections = [:]
        }
    }

    // MARK: HTTP (on `queue`)

    private func accept(_ connection: NWConnection) {
        guard connections.count < Self.maxConnections else { connection.cancel(); return }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed: connection.cancel()
            case .cancelled: self?.connections[id] = nil
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.timeout) { [weak connection] in connection?.cancel() }
        receive(connection, Data())
    }

    private func receive(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, complete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            switch Self.parse(buffer) {
            case let .request(request):
                Task { self.send(await self.handler(request), to: connection, head: request.method == "HEAD") }
            case let .bad(status):
                self.send(Response(status: status), to: connection, head: false)
            case .incomplete:
                if complete || error != nil { connection.cancel() } else { self.receive(connection, buffer) }
            }
        }
    }

    enum Parsed { case request(Request), bad(Int), incomplete }

    static func parse(_ buffer: Data) -> Parsed {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return buffer.count > maxHead ? .bad(431) : .incomplete }
        guard end.lowerBound - buffer.startIndex <= maxHead else { return .bad(431) }
        let lines = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3, first[2].hasPrefix("HTTP/1."), first[1].hasPrefix("/") else { return .bad(400) }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .bad(400) }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil else { return .bad(411) }
        var length = 0
        if let text = headers["content-length"] {
            guard let number = Int(text), number >= 0 else { return .bad(400) }
            length = number
        }
        guard length <= maxBody else { return .bad(413) }
        guard buffer.endIndex - end.upperBound >= length else { return .incomplete }
        let path = first[1].prefix { $0 != "?" }
        return .request(Request(method: String(first[0]), path: String(path), headers: headers,
                                body: Data(buffer[end.upperBound..<(end.upperBound + length)])))
    }

    private static let reasons = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
                                  405: "Method Not Allowed", 409: "Conflict", 411: "Length Required", 413: "Content Too Large",
                                  429: "Too Many Requests", 431: "Request Header Fields Too Large"]

    private func send(_ response: Response, to connection: NWConnection, head: Bool) {
        var text = "HTTP/1.1 \(response.status) \(Self.reasons[response.status] ?? "Error")\r\n"
            + "Content-Type: \(response.type); charset=utf-8\r\nContent-Length: \(response.body.count)\r\n"
            + "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n"
        for (name, value) in response.headers { text += "\(name): \(value)\r\n" }
        var data = Data((text + "\r\n").utf8)
        if !head { data.append(response.body) }
        connection.send(content: data, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }
}
