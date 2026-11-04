import AMDBCore
import Foundation

/// One version per title: what a new Get replaces. Pure, so every rule is tested without put.io.
public enum VersionReplacer {
    /// Running downloads a Get for `target` replaces: the same movie; the same episode; for a season, that season's
    /// own downloads and its episodes'; for a whole show, all of its downloads. An episode never replaces its
    /// season's download (that holds more than the episode).
    public static func superseded(by target: TransferTarget, running: [TrackedTransfer]) -> [TrackedTransfer] {
        guard target.tmdbID > 0 else { return [] }
        return running.filter { item in
            let other = item.pending
            guard !item.notified, other.tmdbID == target.tmdbID, other.kind == target.kind else { return false }
            guard target.kind == .tv else { return true }
            switch (target.season, target.episode) {
            case let (season?, episode?): return other.season == season && other.episode == episode
            case let (season?, nil): return other.season == season
            default: return true
            }
        }
    }

    /// Watch state to carry from an old copy to the new one.
    public struct Carry: Sendable, Hashable {
        public let from: Int64
        public let to: Int64
    }

    /// One thing to delete: a whole download (all of whose videos the new version replaces) or one old video.
    public struct Removal: Sendable, Hashable {
        public let deleteID: Int64
        public let isFolder: Bool
        /// The library's old videos it takes with it.
        public let oldFileIDs: [Int64]
        public let carries: [Carry]
    }

    /// What goes now that `newEntries` (the new download's videos, in the library) are ready: every other copy of
    /// the same movie or episode. A download goes whole when all of its videos are such copies; otherwise only the
    /// copies go.
    public static func removals(newEntries: [LibraryEntry], library: [LibraryEntry], folders: [PutioFile],
                                topLevelFolders: [String] = [DefaultFolders.movies, DefaultFolders.tv]) -> [Removal] {
        // Only put.io's copies: nothing on Plex, Jellyfin, WebDAV or in a folder is ever deleted from here.
        let library = library.filter(\.isPutio)
        let newIDs = Set(newEntries.map(\.id))
        var newByKey: [String: Int64] = [:]
        for entry in newEntries { if let key = key(entry) { newByKey[key] = newByKey[key] ?? entry.id } }
        let old = library.filter { entry in !newIDs.contains(entry.id) && key(entry).map { newByKey[$0] != nil } == true }
        guard !old.isEmpty else { return [] }

        let places = Places(folders: folders, topLevelFolders: topLevelFolders)
        var downloadOf: [Int64: Int64] = [:]
        for entry in library { if let download = places.download(entry) { downloadOf[entry.id] = download } }
        let oldIDs = Set(old.map(\.id))
        func carry(_ entry: LibraryEntry) -> Carry? { key(entry).flatMap { newByKey[$0] }.map { Carry(from: entry.id, to: $0) } }

        var removals: [Removal] = []
        var handled: Set<Int64> = []
        for entry in old where !handled.contains(entry.id) {
            if let download = downloadOf[entry.id] {
                let inside = library.filter { downloadOf[$0.id] == download }
                if inside.allSatisfy({ oldIDs.contains($0.id) }) {
                    handled.formUnion(inside.map(\.id))
                    removals.append(Removal(deleteID: download, isFolder: true, oldFileIDs: inside.map(\.id),
                                            carries: inside.compactMap(carry)))
                    continue
                }
            }
            handled.insert(entry.id)
            removals.append(Removal(deleteID: entry.id, isFolder: false, oldFileIDs: [entry.id], carries: [carry(entry)].compactMap { $0 }))
        }
        return removals
    }

    /// A movie, or one episode of a show; nil for what can't be told apart (no match, a show without an episode).
    static func key(_ entry: LibraryEntry) -> String? {
        guard let match = entry.match, match.tmdbID > 0 else { return nil }
        switch match.mediaType {
        case .movie: return "movie-\(match.tmdbID)"
        case .tv:
            guard let season = match.season, let episode = match.episode else { return nil }
            return "tv-\(match.tmdbID)-s\(season)e\(episode)"
        default: return nil
        }
    }

    /// Where videos sit below Movies / TV Series, to find the download each came in.
    struct Places {
        let byID: [Int64: PutioFile]
        let roots: Set<Int64>
        let tvRoots: Set<Int64>

        init(folders: [PutioFile], topLevelFolders: [String]) {
            byID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let rootFolders = folders.filter { folder in
                (folder.parentId ?? 0) == 0 && topLevelFolders.contains { DefaultFolders.sameName($0, folder.name) }
            }
            roots = Set(rootFolders.map(\.id))
            tvRoots = Set(rootFolders.filter { DefaultFolders.sameName(DefaultFolders.tv, $0.name) }.map(\.id))
        }

        func download(_ entry: LibraryEntry) -> Int64? {
            var path: [Int64] = []
            var current = entry.file.parentId
            while let id = current, path.count < 64 {
                if roots.contains(id) { return RoomPlanner.downloadFolder(chain: path, byID: byID, tvRoots: tvRoots) }
                guard id != 0, byID[id] != nil else { return nil }
                path.append(id)
                current = byID[id]?.parentId
            }
            return nil
        }
    }
}
