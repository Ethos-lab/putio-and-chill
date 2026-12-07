import Foundation

/// Community intro times for TV episodes from TheIntroDB (theintrodb.org): read only, no key, one episode per request,
/// asked while that episode plays (never for a whole library).
public struct TheIntroDBClient: Sendable {
    private let endpoint: URL
    private let http: HTTPRequester

    public init(transport: any HTTPTransport, endpoint: URL = URL(string: "https://api.theintrodb.org/v4/media")!,
                rateLimitBackoff: Duration = .seconds(1)) {
        self.endpoint = endpoint
        self.http = HTTPRequester(service: "theintrodb", transport: transport, rateLimitBackoff: rateLimitBackoff)
    }

    /// The episode's intro in seconds (season and episode in TMDB's numbering): the first `intro` entry with an end, a
    /// missing start meaning the very beginning. nil when TheIntroDB knows none (404, whatever its `code`, or no entry
    /// with an end). Throws when the answer is unknown (rate limited, any other failure): callers don't keep that.
    public func introRange(showTMDBID: Int, season: Int, episode: Int, durationMs: Int?) async throws -> ClosedRange<Double>? {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "tmdb_id", value: String(showTMDBID)),
                     URLQueryItem(name: "season", value: String(season)),
                     URLQueryItem(name: "episode", value: String(episode))]
        if let durationMs, durationMs > 0 { items.append(URLQueryItem(name: "duration_ms", value: String(durationMs))) }
        components.queryItems = items
        let request = URLRequest.get(components.url!, headers: ["Accept": "application/json"])
        let (data, response) = try await http.response(request)
        switch response.statusCode {
        case 200..<300: break
        case 404: return nil
        default: throw AppError.http(service: "theintrodb", status: response.statusCode)
        }
        let body: Response
        do {
            body = try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw AppError.decoding(service: "theintrodb", detail: String(describing: error))
        }
        for segment in body.intro ?? [] {
            guard let endMs = segment.end_ms else { continue }
            let start = (segment.start_ms ?? 0) / 1000
            let end = endMs / 1000
            if end > start { return start...end }
        }
        return nil
    }

    struct Response: Decodable {
        struct Segment: Decodable {
            /// Milliseconds; a number with a fraction too (`12345.0`).
            let start_ms: Double?
            let end_ms: Double?
        }
        let intro: [Segment]?
    }
}
