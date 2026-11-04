import AMDBCore
import Foundation

/// put.io as a library source: today's put.io code behind `MediaSource`, behaving exactly as before.
public struct PutioSource: MediaSource {
    public let putio: any PutioService
    let maxFolders: Int
    let parallelism: Int

    public init(putio: any PutioService, maxFolders: Int = 2000, parallelism: Int = 6) {
        self.putio = putio
        self.maxFolders = maxFolders
        self.parallelism = max(parallelism, 1)
    }

    public var key: SourceKey { .putio }
    public var displayName: String { "put.io" }

    public func library() async throws -> [SourceItem] { try await walk().items }

    /// Every video (unmatched) in what `scope` covers, and every folder seen on the way (`LibraryIndex` keeps those as
    /// its folder tree).
    func walk(scope: LibraryScope = .standard) async throws -> (items: [SourceItem], folders: [PutioFile]) {
        var folders: [PutioFile] = []
        let found = try await LibraryIndex.walk(putio, scope: scope, maxFolders: maxFolders, parallelism: parallelism) {
            folders.append($0)
        }
        let items = found.map { SourceItem(entry: LibraryEntry(file: $0.file, match: nil, folderName: $0.folder)) }
        return (items, folders)
    }

    /// `.hls`: put.io's stream without its subtitle tracks (the app draws subtitles itself); `.original`: the file.
    public func playback(for entry: LibraryEntry, prefer: PlaybackPreference) async throws -> SourcePlayback {
        let putio = putio
        let fileID = entry.id
        switch prefer {
        case .hls:
            return SourcePlayback(url: putio.hlsURL(fileID: fileID, subtitles: false), kind: .hls, fileSize: entry.file.size)
        case .original:
            return SourcePlayback(url: try await putio.originalURL(fileID: fileID), kind: .original, fileSize: entry.file.size,
                                  refresh: { try? await putio.originalURL(fileID: fileID) })
        }
    }

    /// put.io's start-from (it doesn't keep a watched flag: 0 after a started position means watched elsewhere).
    public func position(for entry: LibraryEntry) async throws -> SourceProgress {
        SourceProgress(seconds: try await putio.startFrom(fileID: entry.id), played: false)
    }

    /// Positions go to put.io's start-from; watched forgets it. Starting playback sends nothing.
    public func report(_ event: PlaybackReport, for entry: LibraryEntry) async {
        switch event {
        case .started:
            return
        case let .progress(seconds, _), let .stopped(seconds):
            try? await send(seconds, fileID: entry.id)
        case .played:
            try? await send(0, fileID: entry.id)
        }
    }

    /// Saves a position in put.io (0 forgets it), reporting whether put.io took it (`PlaybackSession` retries and
    /// keeps unsent positions pending).
    func send(_ seconds: Int, fileID: Int64) async throws {
        try await LibraryIndex.send(seconds, fileID: fileID, to: putio)
    }

    /// None here: put.io's subtitles go through their own path (`AppModel.subtitleFinder`, `PutioSubtitleSource`:
    /// listed and read with the account's token, cached for offline copies), as before other sources existed.
    public func subtitles(for entry: LibraryEntry) async throws -> [SourceSubtitle] { [] }
}
