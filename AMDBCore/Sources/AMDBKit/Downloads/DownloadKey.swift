import AMDBCore
import Foundation

/// What a download is of, not which put.io file it came from: two copies of the same movie or episode share a key.
/// Written `m:<tmdb>`, `e:<tmdb>:<season>:<episode>`, or the put.io file id for a file with no match.
public enum DownloadKey: Hashable, Codable, Sendable {
    case movie(tmdb: Int)
    case episode(tmdb: Int, season: Int, episode: Int)
    case file(Int64)

    public static func of(_ entry: LibraryEntry) -> DownloadKey {
        guard let match = entry.match else { return .file(entry.id) }
        switch match.mediaType {
        case .movie:
            return .movie(tmdb: match.tmdbID)
        case .tv:
            if let season = match.season, let episode = match.episode {
                return .episode(tmdb: match.tmdbID, season: season, episode: episode)
            }
            return .file(entry.id)
        default:
            return .file(entry.id)
        }
    }

    public var text: String {
        switch self {
        case let .movie(tmdb): "m:\(tmdb)"
        case let .episode(tmdb, season, episode): "e:\(tmdb):\(season):\(episode)"
        case let .file(id): "\(id)"
        }
    }
}
