import Foundation

/// What the duplicate rule needs of a finished copy (the app's record has more).
public struct DownloadRecordSummary: Equatable, Sendable {
    public let fileID: Int64
    public let bytes: Int64
    public init(fileID: Int64, bytes: Int64) { self.fileID = fileID; self.bytes = bytes }
}

public enum DownloadDuplicates {
    /// The file id of the copy to keep: the one played last, else the larger (then the lower id, so it is stable).
    /// nil when there are no copies. `lastPlayed` is by file id; copies never played are not in it.
    public static func keep(_ copies: [DownloadRecordSummary], lastPlayed: [Int64: Date]) -> Int64? {
        let best = copies.min { a, b in
            switch (lastPlayed[a.fileID], lastPlayed[b.fileID]) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.bytes != b.bytes ? a.bytes > b.bytes : a.fileID < b.fileID
            }
        }
        return best?.fileID
    }
}
