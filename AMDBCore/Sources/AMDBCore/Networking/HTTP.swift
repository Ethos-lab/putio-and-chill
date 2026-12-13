import Foundation
import os

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// It's been replaced by a fresh one (`RenewingTransport`): let go of its connections once in-flight requests end.
    func retire()
}

extension HTTPTransport {
    public func retire() {}
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request, delegate: CredentialRedirectGuard())
        guard let http = response as? HTTPURLResponse else { throw AppError.transport("non-HTTP response") }
        return (data, http)
    }

    public func retire() {
        if session !== URLSession.shared { session.finishTasksAndInvalidate() }
    }
}

/// What a redirect may carry along. A hand-set `Authorization` (a WebDAV server's Basic sign-in) belongs to the
/// origin it was meant for: when a redirect changes scheme, host or port, the header is removed, so a server (or
/// anyone who can make it redirect) can't collect the password at another address.
///
/// URLSession itself already drops `Authorization` on every redirect, same origin or not, before the delegate runs
/// (checked against a real URLSession in `HTTPTests.urlSessionDropsAuthorizationOnARedirect`): this guard is defense in
/// depth, should that ever change. So a server that redirects (http → https among them) answers the redirected
/// request without the sign-in, usually with a 401.
public enum RedirectPolicy {
    /// `target` as it should be sent when `from` (the URL that answered with the redirect) sent it there.
    public static func request(_ target: URLRequest, redirectedFrom from: URL?) -> URLRequest {
        guard !sameOrigin(from, target.url) else { return target }
        var request = target
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        request.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
        return request
    }

    /// Same scheme, host (any case) and port (the scheme's default when not written).
    public static func sameOrigin(_ a: URL?, _ b: URL?) -> Bool {
        guard let a, let b, let left = origin(a), let right = origin(b) else { return false }
        return left == right
    }

    private static func origin(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased() else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : 0)
        return "\(scheme)://\(host):\(port)"
    }
}

/// The per-request delegate `URLSessionTransport` sends with: applies `RedirectPolicy` to every redirect.
final class CredentialRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(RedirectPolicy.request(request, redirectedFrom: response.url))
    }
}

/// URL sessions that keep nothing on disk (no URL cache, cookies or credentials), for requests whose URLs or headers
/// carry a token (a Jellyfin server's API key rides in its stream and subtitle URLs): none of it lands in the app's
/// shared URL cache. A request that hears nothing for `timeout` seconds is given up.
public enum UncachedSession {
    public static func make(timeout: TimeInterval = 30) -> URLSession {
        URLSession(configuration: configuration(timeout: timeout))
    }

    /// One for the app's lifetime (subtitle files, playlists).
    public static let shared = make()

    public static func configuration(timeout: TimeInterval = 30) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        return configuration
    }
}

/// Sends requests over its own connection and starts a fresh one when that stops answering.
///
/// One HTTP/2 connection carries every request to a host. If it dies silently (Wi-Fi to cellular, the phone asleep,
/// a router forgetting it) URLSession keeps queueing requests on it: each times out on its own, but the connection
/// can linger for many minutes, so every title page stays blank until the app restarts. A request that times out
/// or loses its connection here drops the whole session and, for a GET, is tried once more on a new one.
public final class RenewingTransport: HTTPTransport, @unchecked Sendable {
    static let log = Logger(subsystem: "app.amdb", category: "network")

    private let makeConnection: @Sendable () -> any HTTPTransport
    /// A GET that lost its connection is tried once more on the fresh one (off: it just fails, so a timeout isn't
    /// waited for twice).
    private let retries: Bool
    private let lock = NSLock()
    private var current: any HTTPTransport
    private var generation = 0

    public init(retries: Bool = true,
                makeConnection: @escaping @Sendable () -> any HTTPTransport = { URLSessionTransport(session: RenewingTransport.apiSession()) }) {
        self.retries = retries
        self.makeConnection = makeConnection
        current = makeConnection()
    }

    /// A session for small API calls: an answer that takes over 15 s isn't coming.
    public static func apiSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        return URLSession(configuration: configuration)
    }

    /// The connection in use, and which one it is (they're numbered as they're made).
    public var connection: (generation: Int, transport: any HTTPTransport) { lock.withLock { (generation, current) } }

    /// Replaces connection `generation` with a fresh one, unless another request already did.
    public func renew(replacing generation: Int) {
        let stale: (any HTTPTransport)? = lock.withLock {
            guard generation == self.generation else { return nil }
            defer { current = makeConnection(); self.generation += 1 }
            return current
        }
        stale?.retire()
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (generation, transport) = connection
        do {
            return try await transport.send(request)
        } catch let error as URLError where Self.isStale(error) {
            Self.log.notice("\(request.url?.host() ?? "?", privacy: .public) stopped answering (URLError \(error.code.rawValue)); starting a fresh connection")
            renew(replacing: generation)
            guard retries, ["GET", "HEAD"].contains(request.httpMethod ?? "GET") else { throw error }
            let (retryGeneration, retry) = connection
            do {
                return try await retry.send(request)
            } catch let error as URLError where Self.isStale(error) {
                renew(replacing: retryGeneration)
                throw error
            }
        }
    }

    /// Errors that say the connection itself is gone, rather than the server answering or the device being offline.
    static func isStale(_ error: URLError) -> Bool {
        error.code == .timedOut || error.code == .networkConnectionLost
    }
}

extension URLSession {
    /// Hands redirects back as they are instead of following them: for sites that sometimes answer a page with a
    /// redirect to their home page, so that comes back as a 3xx error rather than a download of the home page.
    public static let noRedirects = URLSession(configuration: .default, delegate: NoRedirectsDelegate(), delegateQueue: nil)
}

final class NoRedirectsDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

public enum AppError: Error, Equatable, Sendable {
    case unauthorized(service: String)
    case http(service: String, status: Int)
    case decoding(service: String, detail: String)
    case transport(String)
    case timeout(service: String)
    /// The device has no usable connection (offline, connection dropped, host or DNS unreachable).
    case offline(service: String)
    /// The answer was bigger than a search answer can be (5 MB).
    case tooLarge(service: String)
    /// The service wouldn't take what was sent (put.io refusing a torrent).
    case refused(service: String)

    /// A sentence for people: "put.io answered with error 400."
    public var message: String {
        switch self {
        case let .unauthorized(service): "\(Self.name(service)) needs you to sign in again."
        case let .http(service, status): "\(Self.name(service)) answered with error \(status)."
        case let .decoding(service, _): "\(Self.name(service)) sent something the app couldn't read."
        case let .transport(detail): detail
        case let .timeout(service): "\(Self.name(service)) took too long to answer."
        case let .offline(service): "\(Self.name(service)) can't be reached. Check your connection."
        case let .tooLarge(service): "\(Self.name(service)) sent an answer over 5 MB, so it wasn't read."
        case let .refused(service): "\(Self.name(service)) refused this version. Try another one."
        }
    }

    /// For a Get that failed: "put.io didn't take it: put.io answered with error 503.", or the refusal alone.
    public var getMessage: String {
        if case .refused = self { return message }
        return "put.io didn't take it: \(message)"
    }

    private static func name(_ service: String) -> String {
        switch service.lowercased() {
        case "putio": "put.io"
        case "tmdb": "TMDB"
        default: service
        }
    }
}

public struct HTTPRequester: Sendable {
    public let service: String
    public let transport: any HTTPTransport
    /// First wait after "429 Too Many Requests" when the server doesn't say how long (doubles each retry).
    let rateLimitBackoff: Duration

    public init(service: String, transport: any HTTPTransport, rateLimitBackoff: Duration = .seconds(1)) {
        self.service = service
        self.transport = transport
        self.rateLimitBackoff = rateLimitBackoff
    }

    /// Sends the request; on "429 Too Many Requests" (TMDB allows about 50 a second) waits as long as the server
    /// asks (Retry-After) or 1, 2, 4 s, up to three retries.
    public func data(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await response(request)
        switch response.statusCode {
        case 200..<300: return data
        case 401: throw AppError.unauthorized(service: service)
        default: throw AppError.http(service: service, status: response.statusCode)
        }
    }

    /// The answer whatever its status (after the same 429 retries as `data`), for callers that read the response
    /// itself (a WebDAV server's challenge, where a redirect ended); failures to get one are mapped as in `data`.
    public func response(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        for attempt in 0... {
            let (data, response) = try await send(request)
            if response.statusCode == 429, attempt < 3 {
                let asked = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init).map { Duration.seconds(min($0, 10)) }
                try await Task.sleep(for: asked ?? rateLimitBackoff * (1 << attempt))
                continue
            }
            return (data, response)
        }
        fatalError("unreachable")
    }

    /// URLErrors that mean the device can't reach the network or the host right now.
    static let connectionLost: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff,
        .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
    ]

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let result: (Data, HTTPURLResponse)
        do {
            result = try await transport.send(request)
        } catch let error as AppError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where error.code == .timedOut {
            throw AppError.timeout(service: service)
        } catch let error as URLError where Self.connectionLost.contains(error.code) {
            throw AppError.offline(service: service)
        } catch {
            throw AppError.transport("\(service): \(error.localizedDescription)")
        }
        return result
    }

    public func decode<T: Decodable>(_ type: T.Type, _ request: URLRequest, decoder: JSONDecoder = JSONDecoder()) async throws -> T {
        let body = try await data(request)
        do {
            return try decoder.decode(T.self, from: body)
        } catch {
            throw AppError.decoding(service: service, detail: String(describing: error))
        }
    }
}

extension JSONDecoder {
    public static var snakeCase: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}

extension URLRequest {
    public static func get(_ url: URL, headers: [String: String] = [:]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }

    public static func postJSON(_ url: URL, body: some Encodable, headers: [String: String] = [:]) throws -> URLRequest {
        var request = get(url, headers: headers)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    public static func postForm(_ url: URL, fields: [(String, String)], headers: [String: String] = [:]) -> URLRequest {
        var request = get(url, headers: headers)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.map { "\(formEncode($0.0))=\(formEncode($0.1))" }.joined(separator: "&").utf8)
        return request
    }
}

let unreservedCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

func formEncode(_ value: String) -> String {
    value.addingPercentEncoding(withAllowedCharacters: unreservedCharacters) ?? value
}

/// Decodes an integer sent either as a JSON number or a numeric string (proto3 int64, some search APIs).
public struct LossyInt64: Decodable, Sendable, Hashable {
    public let value: Int64?
    public init(_ value: Int64?) { self.value = value }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Int64.self) {
            value = number
        } else if let text = try? container.decode(String.self) {
            value = Int64(text)
        } else {
            value = nil
        }
    }
}
