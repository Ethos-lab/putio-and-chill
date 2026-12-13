import Foundation

/// What downloads left on the device that no download points to any more: Apple's stream downloads (failed or
/// cancelled tries, written under the title's name) and original files or their resume data. Deleted at launch.
public enum DownloadSweep {
    /// - Parameters:
    ///   - found: what is on disk, as `DownloadPaths.stored` paths (`Library/com.apple.UserManagedAssets…/x.movpkg`,
    ///     `Library/Originals/<id>.<ext>`, `Library/Originals/<id>.resume`).
    ///   - running: where downloads running now are writing (known this session).
    /// - Returns: the paths in `found` to delete. A finished download keeps its file; one on its way keeps what it is
    ///   writing; a stopped or failed original keeps its resume data (tap to carry on).
    public static func orphans(found: [String], records: [DownloadRecord], running: Set<String>, home: String) -> [String] {
        func normal(_ stored: String) -> String {
            DownloadPaths.stored(location: DownloadPaths.resolve(stored: stored, home: home), home: home)
        }
        var keep = Set(running.map(normal))
        var resumable: Set<Int64> = []
        for record in records {
            if case let .done(path) = record.state { keep.insert(normal(path)) }
            if let partial = record.partialPath { keep.insert(normal(partial)) }
            switch record.state {
            case .done, .removed: break
            default: resumable.insert(record.fileID)
            }
        }
        return found.filter { path in
            let path = normal(path)
            if keep.contains(path) { return false }
            let name = (path as NSString).lastPathComponent
            if name.hasSuffix(".resume"), let id = Int64(name.dropLast(".resume".count)) { return !resumable.contains(id) }
            return true
        }
    }
}
