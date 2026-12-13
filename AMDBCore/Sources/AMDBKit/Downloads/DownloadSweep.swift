import Foundation

/// What downloads left on the device that no download points to any more: Apple's stream downloads (failed or
/// cancelled tries, written under the title's name) and original files or their resume data. Deleted at launch.
/// When in doubt a file stays: only what provably belongs to no record and no running download goes.
public enum DownloadSweep {
    /// Whether some stream download may be writing (or have written) a package nobody knows the place of, so no
    /// package can be swept: a running stream task whose place didn't come this session and wasn't saved (re-attached
    /// at launch, started by an older build), or a download on its way with no running task and no saved place (one
    /// build 60 started that finished while the app was closed and reports only after the sweep).
    /// - Parameters:
    ///   - liveStreamIDs: stream download tasks running now; `streamLocations`: their places known this session.
    ///   - liveIDs: every file with a download running or being set up now (stream or original).
    public static func streamPlaceUnknown(records: [DownloadRecord], liveStreamIDs: Set<Int64>, streamLocations: [Int64: String],
                                          liveIDs: Set<Int64>) -> Bool {
        let saved = Dictionary(records.map { ($0.fileID, $0.partialPath) }, uniquingKeysWith: { first, _ in first })
        let runningUnknown = liveStreamIDs.contains { id in streamLocations[id] == nil && (saved[id] ?? nil) == nil }
        let interruptedUnknown = records.contains { record in
            record.state.isActive && record.partialPath == nil && !liveIDs.contains(record.fileID)
                && !liveStreamIDs.contains(record.fileID)
        }
        return runningUnknown || interruptedUnknown
    }

    /// - Parameters:
    ///   - found: what is on disk, as `DownloadPaths.stored` paths (`Library/com.apple.UserManagedAssets…/x.movpkg`,
    ///     `Library/Originals/<id>.<ext>`, `Library/Originals/<id>.resume`).
    ///   - running: where downloads running now are writing or have just written (known this session).
    ///   - liveFileIDs: files with a download task running now (stream or original).
    ///   - unknownLiveStreams: a running stream download's place isn't known (re-attached at launch, started by an
    ///     older build): no stream package can be told apart from its, so none goes.
    /// - Returns: the paths in `found` to delete.
    public static func orphans(found: [String], records: [DownloadRecord], running: Set<String>, liveFileIDs: Set<Int64>,
                               unknownLiveStreams: Bool, home: String) -> [String] {
        func normal(_ stored: String) -> String {
            DownloadPaths.stored(location: DownloadPaths.resolve(stored: stored, home: home), home: home)
        }
        var keep = Set(running.map(normal))
        for record in records {
            if case let .done(path) = record.state { keep.insert(normal(path)) }
            if let partial = record.partialPath { keep.insert(normal(partial)) }
        }
        // Original files are named by file id: any id with a record (in any state) or a running download keeps them.
        let owners = Set(records.map(\.fileID)).union(liveFileIDs)
        return found.filter { path in
            let path = normal(path)
            if keep.contains(path) { return false }
            if path.hasPrefix("Library/Originals/") {
                let name = (path as NSString).lastPathComponent
                guard let id = Int64(name.split(separator: ".").first ?? "") else { return false }
                return !owners.contains(id)
            }
            if path.hasSuffix(".movpkg") { return !unknownLiveStreams }
            // Anything else isn't the downloads' to delete.
            return false
        }
    }
}
