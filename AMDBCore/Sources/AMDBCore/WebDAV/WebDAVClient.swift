import Foundation

/// A WebDAV account's username and password (sent as HTTP Basic auth: the only sign-in supported; a server that
/// accepts only Digest fails with `WebDAVError.digestOnly`).
public struct WebDAVCredentials: Sendable, Hashable {
    public let username: String
    public let password: String

    public init(username: String, password: String) {
        self.username = username; self.password = password
    }
}

extension WebDAVCredentials: CustomStringConvertible, CustomDebugStringConvertible {
    /// Never shows the password.
    public var description: String { "WebDAVCredentials(username: \(username), password: •••)" }
    public var debugDescription: String { description }
}

/// One file or folder in a WebDAV listing.
public struct WebDAVEntry: Sendable, Hashable {
    /// Decoded (no percent escapes), relative to the server address's own path, starting with "/"; a folder's ends
    /// with "/". E.g. "/movies/Sintel (2010)/Sintel (2010).mkv".
    public let path: String
    public let isFolder: Bool
    /// `getcontentlength`; nil for folders and when the server doesn't say.
    public let size: Int64?
    /// `getlastmodified`.
    public let modified: Date?
    /// `getcontenttype`, e.g. "video/x-matroska".
    public let contentType: String?

    public init(path: String, isFolder: Bool, size: Int64?, modified: Date?, contentType: String?) {
        self.path = path; self.isFolder = isFolder; self.size = size; self.modified = modified; self.contentType = contentType
    }

    private var components: [Substring] { path.split(separator: "/") }

    /// The last path component ("Sintel (2010).mkv", or a folder's name).
    public var name: String { components.last.map(String.init) ?? "" }

    /// The name of the folder it's in; nil at the top of the server.
    public var parentName: String? {
        let parts = components
        return parts.count >= 2 ? String(parts[parts.count - 2]) : nil
    }
}

/// Why a WebDAV server can't be used, beyond the usual `AppError`s.
public enum WebDAVError: Error, LocalizedError, Equatable, CaseIterable {
    /// It asks for a sign-in, and only with Digest (the app signs in with Basic).
    case digestOnly
    /// An http:// address that redirects to https://: the redirected request goes without the sign-in (URLSession
    /// drops it), so the server answers 401.
    case movedToHTTPS

    public var errorDescription: String? {
        switch self {
        case .digestOnly: "This server asks for Digest sign-in, which isn't supported."
        case .movedToHTTPS: "The server moved to https:// — use that address."
        }
    }
}

/// An authentication scheme a server asks for (`WWW-Authenticate`), with its realm (nil when it names none).
public struct WebDAVChallenge: Sendable, Hashable {
    /// "Basic" or "Digest".
    public let scheme: String
    public let realm: String?

    public init(scheme: String, realm: String?) { self.scheme = scheme; self.realm = realm }
}

/// A WebDAV server, read-only: folder listings (`PROPFIND`, `Depth: 1`) and file URLs to play. Credentials, when
/// there are any, go in each request's `Authorization` header (HTTP Basic only), never in a listing's URL. A 401 is
/// `AppError.unauthorized`, or `WebDAVError` when it can tell why (a Digest-only server, an http→https redirect).
public struct WebDAVClient: Sendable {
    public let baseURL: URL
    public let credentials: WebDAVCredentials?
    private let http: HTTPRequester

    public init(baseURL: URL, credentials: WebDAVCredentials?, transport: any HTTPTransport) {
        self.baseURL = baseURL
        self.credentials = credentials.flatMap { $0.username.isEmpty ? nil : $0 }
        self.http = HTTPRequester(service: "webdav", transport: transport)
    }

    static let propfindBody = """
    <?xml version="1.0" encoding="utf-8"?>
    <D:propfind xmlns:D="DAV:"><D:prop><D:resourcetype/><D:getcontentlength/><D:getlastmodified/><D:getcontenttype/></D:prop></D:propfind>
    """

    // MARK: Listing

    /// What's directly in a folder (the folder itself left out). `path` is relative to the server's address, "/" for
    /// its top; a trailing "/" is added when missing.
    public func list(path: String) async throws -> [WebDAVEntry] {
        let folder = path.hasSuffix("/") ? path : path + "/"
        var request = URLRequest(url: url(folder))
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/xml, text/xml", forHTTPHeaderField: "Accept")
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        request.httpBody = Data(Self.propfindBody.utf8)
        let body = try await send(request)
        do {
            return try Self.parse(body, requested: folder, basePath: basePath)
        } catch WebDAVParseError.addressMismatch {
            throw AppError.decoding(service: "webdav", detail: "the server's folders aren't under the address that was entered")
        } catch {
            throw AppError.decoding(service: "webdav", detail: String(describing: error))
        }
    }

    /// The body of a 2xx answer; a 401 says why when it can (`WebDAVError`), other statuses are `AppError.http`.
    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await http.response(request)
        switch response.statusCode {
        case 200..<300:
            return data
        case 401:
            if request.url?.scheme?.lowercased() == "http", response.url?.scheme?.lowercased() == "https" {
                throw WebDAVError.movedToHTTPS
            }
            let asked = Self.challenges(fromHeader: response.value(forHTTPHeaderField: "WWW-Authenticate") ?? "")
            if !asked.isEmpty, !asked.contains(where: { $0.scheme == "Basic" }) { throw WebDAVError.digestOnly }
            throw AppError.unauthorized(service: http.service)
        default:
            throw AppError.http(service: http.service, status: response.statusCode)
        }
    }

    /// The `Authorization` header value; nil without credentials.
    var authorization: String? {
        credentials.map { "Basic " + Data("\($0.username):\($0.password)".utf8).base64EncodedString() }
    }

    /// The headers that sign a request in (`Authorization`, Basic); empty without credentials. For a player fetching
    /// files itself.
    public var authorizationHeaders: [String: String] { authorization.map { ["Authorization": $0] } ?? [:] }

    // MARK: Files

    /// A file's URL, for the players: Apple's answers the server's challenge from the app's credential storage, the
    /// built-in one sends `authorizationHeaders`.
    public func fileURL(path: String) -> URL { url(path) }

    /// A (small) file's bytes, signed in like a listing: a subtitle file next to a video. A file over `maxFileBytes`
    /// isn't one: its size is asked first (`HEAD`), and when the server says it's bigger nothing is downloaded (one
    /// that doesn't say is downloaded and then checked).
    public func data(path: String) async throws -> Data {
        var request = URLRequest(url: url(path))
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        var head = request
        head.httpMethod = "HEAD"
        if let (_, response) = try? await http.response(head), (200..<300).contains(response.statusCode),
           let length = response.value(forHTTPHeaderField: "Content-Length").flatMap({ Int64($0.trimmingCharacters(in: .whitespaces)) }),
           length > Self.maxFileBytes {
            throw tooBig(path)
        }
        let body = try await send(request)
        guard body.count <= Self.maxFileBytes else { throw tooBig(path) }
        return body
    }

    private func tooBig(_ path: String) -> AppError {
        AppError.decoding(service: "webdav", detail: "\(path) is larger than \(Self.maxFileBytes / 1_048_576) MB")
    }

    /// The most `data(path:)` reads: a subtitle file is far smaller; anything bigger isn't one.
    public static let maxFileBytes = 5 * 1_048_576

    /// The schemes and realms the server asks for, read from an unauthenticated `HEAD` of `path` (empty when it
    /// answers without asking). Digest ones are listed too (to tell a Digest-only server apart), but only Basic is
    /// ever answered.
    public func challenges(path: String) async throws -> [WebDAVChallenge] {
        var request = URLRequest(url: url(path))
        request.httpMethod = "HEAD"
        let (_, response) = try await http.transport.send(request)
        guard response.statusCode == 401 else { return [] }
        return Self.challenges(fromHeader: response.value(forHTTPHeaderField: "WWW-Authenticate") ?? "")
    }

    /// Basic and Digest challenges in a `WWW-Authenticate` value (several may be joined by commas); other schemes are
    /// left out.
    public static func challenges(fromHeader header: String) -> [WebDAVChallenge] {
        // Scheme names are found with quoted strings blanked out (a realm may hold commas and spaces).
        var masked = Array(header.utf16)
        var quoted = false
        for index in masked.indices {
            if masked[index] == 0x22 { quoted.toggle() } else if quoted { masked[index] = 0x78 }
        }
        let maskedText = String(decoding: masked, as: UTF16.self) as NSString
        let text = header as NSString
        guard let schemes = try? NSRegularExpression(pattern: #"(?:^|,)\s*([A-Za-z][A-Za-z0-9._~+/-]*)(?=\s|,|$)"#),
              let realm = try? NSRegularExpression(pattern: #"(?:^|[\s,])realm\s*=\s*(?:"([^"]*)"|([^\s,]+))"#,
                                                   options: [.caseInsensitive]) else { return [] }
        let found = schemes.matches(in: maskedText as String, range: NSRange(location: 0, length: maskedText.length))
        return found.enumerated().compactMap { index, match in
            let scheme = text.substring(with: match.range(at: 1)).lowercased()
            guard scheme == "basic" || scheme == "digest" else { return nil }
            let start = match.range.location + match.range.length
            let end = index + 1 < found.count ? found[index + 1].range.location : text.length
            let parameters = NSRange(location: start, length: end - start)
            var name: String?
            if let hit = realm.firstMatch(in: header, range: parameters) {
                let quotedRange = hit.range(at: 1), bareRange = hit.range(at: 2)
                name = quotedRange.location != NSNotFound ? text.substring(with: quotedRange) : text.substring(with: bareRange)
            }
            return WebDAVChallenge(scheme: scheme == "basic" ? "Basic" : "Digest", realm: name)
        }
    }

    // MARK: URLs

    /// The address's own path, percent-encoded, without a trailing "/" ("" at the server's top).
    private var basePath: String {
        var path = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        while path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// `path` (decoded, from the address's path) under the address, each segment percent-encoded.
    private func url(_ path: String) -> URL {
        var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        let relative = path.hasPrefix("/") ? path : "/" + path
        parts.percentEncodedPath = basePath + relative.split(separator: "/", omittingEmptySubsequences: false)
            .map { Self.encode(String($0)) }.joined(separator: "/")
        parts.query = nil
        parts.fragment = nil
        return parts.url ?? baseURL
    }

    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreservedCharacters) ?? text
    }

    // MARK: Parsing

    /// The entries of a `207 Multi-Status` answer to a `PROPFIND` of `requested` (decoded, relative to the address):
    /// only what's directly in that folder. The first response is the folder itself when it's a collection whose path
    /// ends with the requested folder and starts with the typed address's path (or a leading part of it; see
    /// `ownBase`); it then tells where the server really keeps the address's path (`/dav/` for a typed `/DAV`, compared
    /// without case). A server that leaves the folder itself out has its first child kept. Anything that is the folder
    /// under another spelling, an ancestor, a sibling or deeper than one level is left out (the address's path and the
    /// requested folder are compared without case). Hrefs may be absolute paths or full URLs, percent-encoded or not
    /// (decoded once); only their paths are compared (a full URL's scheme and host are ignored: every request goes to
    /// the address's own host, whatever a listing names); any namespace prefix (or none) is fine. Properties come only
    /// from a `propstat` whose status is 200 (or that has none); a response whose own status isn't 2xx is left out.
    /// `basePath` is the address's percent-encoded path. A top listing (`requested` "/") whose members are none of the
    /// address's children is an error: the address and the server's paths disagree.
    static func parse(_ data: Data, requested: String, basePath: String) throws -> [WebDAVEntry] {
        let responses = try MultistatusParser.parse(data)
        let typedBase = segments(decode(basePath))
        let wanted = segments(requested)
        let dates = HTTPDate()
        var members: [(response: MultistatusParser.Response, parts: [String], isFolder: Bool)] = []
        for response in responses {
            guard let href = response.href, !href.isEmpty else { continue }
            let path = decode(hrefPath(href))
            members.append((response, segments(path), response.isCollection || path.hasSuffix("/")))
        }
        var base = typedBase
        var rest = members[...]
        if let first = members.first, first.isFolder {
            if let own = ownBase(first.parts, requested: wanted, typedBase: typedBase) {
                rest = members.dropFirst()
                base = own
            } else if let own = proxiedBase(first.parts, others: members.dropFirst().map(\.parts), requested: wanted) {
                // Behind a reverse proxy that adds a prefix the address doesn't have (typed "/", hrefs "/dav/…").
                rest = members.dropFirst()
                base = own
            }
        }
        var entries: [WebDAVEntry] = []
        var seen = Set<String>()
        var anyMember = false
        for member in rest {
            anyMember = true
            let parts = member.parts
            guard parts.count == base.count + wanted.count + 1, same(Array(parts.prefix(base.count)), base),
                  same(Array(parts[base.count..<(base.count + wanted.count)]), wanted),
                  let name = parts.last else { continue }
            let path = "/" + (wanted + [name]).joined(separator: "/") + (member.isFolder ? "/" : "")
            guard seen.insert(path).inserted else { continue }
            let response = member.response
            entries.append(WebDAVEntry(
                path: path, isFolder: member.isFolder,
                size: member.isFolder ? nil : response.contentLength.flatMap { Int64($0.trimmingCharacters(in: .whitespacesAndNewlines)) },
                modified: response.lastModified.flatMap(dates.parse),
                contentType: member.isFolder ? nil : response.contentType.flatMap { $0.isEmpty ? nil : $0 }))
        }
        if entries.isEmpty, anyMember, wanted.isEmpty { throw WebDAVParseError.addressMismatch }
        return entries
    }

    /// When `parts` (the first response's path) is the requested folder itself: the server's own spelling of the
    /// address's path, what's left once the requested folder's segments are taken off its end. It counts only when that
    /// end is the requested folder and what's left is the typed address's path or a leading part of it (compared
    /// without case); nil otherwise (a server that leaves the folder itself out and starts with one of its children).
    static func ownBase(_ parts: [String], requested wanted: [String], typedBase: [String]) -> [String]? {
        guard parts.count >= wanted.count, same(Array(parts.suffix(wanted.count)), wanted) else { return nil }
        let own = Array(parts.dropLast(wanted.count))
        guard own.count <= typedBase.count, same(Array(typedBase.prefix(own.count)), own) else { return nil }
        return own
    }

    /// The server's own spelling of the address's path when the first response is the requested folder under a prefix
    /// the typed address doesn't have: it ends with the requested folder, and every other member is its direct child
    /// (so it can't be a child itself). nil without other members to confirm it.
    static func proxiedBase(_ parts: [String], others: [[String]], requested wanted: [String]) -> [String]? {
        guard !others.isEmpty, parts.count >= wanted.count, same(Array(parts.suffix(wanted.count)), wanted),
              others.allSatisfy({ $0.count == parts.count + 1 && same(Array($0.prefix(parts.count)), parts) }) else { return nil }
        return Array(parts.dropLast(wanted.count))
    }

    /// A path's segments, `.` and `..` resolved and empty ones dropped.
    static func segments(_ path: String) -> [String] {
        var parts: [String] = []
        for part in path.split(separator: "/") {
            if part == "." { continue }
            if part == ".." { _ = parts.popLast(); continue }
            parts.append(String(part))
        }
        return parts
    }

    private static func same(_ a: [String], _ b: [String]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.caseInsensitiveCompare($1) == .orderedSame }
    }

    /// An href's path part: a full URL's scheme and host are dropped, and so is any query.
    private static func hrefPath(_ href: String) -> String {
        var text = href.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scheme = text.range(of: "://") {
            let afterHost = text[scheme.upperBound...].firstIndex(of: "/") ?? text.endIndex
            text = String(text[afterHost...])
        }
        if let query = text.firstIndex(of: "?") { text = String(text[..<query]) }
        return text
    }

    private static func decode(_ text: String) -> String { text.removingPercentEncoding ?? text }
}

/// RFC 1123 dates ("Thu, 29 Oct 2026 21:13:06 GMT"), as `getlastmodified` has them; RFC 850 and ISO 8601 too.
private struct HTTPDate {
    private let formatters: [DateFormatter] = ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz", "EEE MMM d HH:mm:ss yyyy"]
        .map { format in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "GMT")
            formatter.dateFormat = format
            return formatter
        }

    func parse(_ raw: String) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for formatter in formatters { if let date = formatter.date(from: text) { return date } }
        return ISO8601DateFormatter().date(from: text)
    }
}

/// Reads a `multistatus` document into its responses: href, whether it's a collection, and the three properties.
/// Elements are matched by local name, so `D:`, `d:`, a default namespace and prefixes redeclared on nested elements
/// all read alike. A document with an undeclared prefix (not namespace-well-formed) is read again without namespace
/// processing.
private final class MultistatusParser: NSObject, XMLParserDelegate {
    struct Response {
        var href: String?
        var isCollection = false
        var contentLength: String?
        var lastModified: String?
        var contentType: String?
        /// The response's own status (one without `propstat`s, e.g. a 404 member).
        var status: String?
    }

    private struct Properties {
        var isCollection = false
        var contentLength: String?
        var lastModified: String?
        var contentType: String?
        var status: String?
    }

    private let namespaces: Bool
    private var stack: [String] = []
    private var text = ""
    private var response: Response?
    private var properties: Properties?
    private(set) var responses: [Response] = []
    private(set) var sawMultistatus = false

    private init(namespaces: Bool) { self.namespaces = namespaces }

    static func parse(_ data: Data) throws -> [Response] {
        var lastError: Error?
        for namespaces in [true, false] {
            let delegate = MultistatusParser(namespaces: namespaces)
            let parser = XMLParser(data: data)
            parser.shouldProcessNamespaces = namespaces
            parser.delegate = delegate
            if parser.parse(), delegate.sawMultistatus { return delegate.responses }
            lastError = parser.parserError ?? WebDAVParseError.notMultistatus
        }
        throw lastError ?? WebDAVParseError.notMultistatus
    }

    private func local(_ name: String) -> String {
        let local = name.split(separator: ":").last.map(String.init) ?? name
        return local.lowercased()
    }

    private var parent: String? { stack.dropLast().last }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        let name = local(elementName)
        stack.append(name)
        text = ""
        switch name {
        case "multistatus": sawMultistatus = true
        case "response" where parent == "multistatus": response = Response()
        case "propstat" where response != nil: properties = Properties()
        case "collection" where stack.dropLast().contains("resourcetype"): properties?.isCollection = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { text += String(decoding: CDATABlock, as: UTF8.self) }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName name: String?) {
        let name = local(elementName)
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (name, parent) {
        case ("href", "response"): response?.href = value
        case ("status", "response"): response?.status = value
        case ("status", "propstat"): properties?.status = value
        case ("getcontentlength", "prop"): properties?.contentLength = value
        case ("getlastmodified", "prop"): properties?.lastModified = value
        case ("getcontenttype", "prop"): properties?.contentType = value
        case ("propstat", _):
            if let found = properties, Self.isOK(found.status) {
                if found.isCollection { response?.isCollection = true }
                if let length = found.contentLength, !length.isEmpty { response?.contentLength = length }
                if let modified = found.lastModified, !modified.isEmpty { response?.lastModified = modified }
                if let type = found.contentType, !type.isEmpty { response?.contentType = type }
            }
            properties = nil
        case ("response", "multistatus"):
            if let found = response, found.status.map(Self.isSuccess) ?? true { responses.append(found) }
            response = nil
        default: break
        }
        stack.removeLast()
        text = ""
    }

    /// A propstat's status: 200 (or none given).
    private static func isOK(_ status: String?) -> Bool {
        guard let status else { return true }
        return statusCode(status) == 200
    }

    private static func isSuccess(_ status: String) -> Bool { (200..<300).contains(statusCode(status) ?? 0) }

    /// "HTTP/1.1 200 OK" → 200.
    private static func statusCode(_ status: String) -> Int? {
        status.split(separator: " ").dropFirst().first.flatMap { Int($0) }
    }
}

enum WebDAVParseError: Error {
    case notMultistatus
    /// The server listed members, none under the address's folder (its paths aren't the address's).
    case addressMismatch
}
