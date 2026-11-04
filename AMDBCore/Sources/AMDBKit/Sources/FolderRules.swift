import AMDBCore
import Foundation

/// What a folder source (a WebDAV server; Files-app folders) reads: which files are videos, which folders are left
/// out, and how far it goes.
public enum FolderRules {
    /// Folders below the top that are still read (the top is depth 0).
    public static let maxDepth = 6
    /// Videos per source; the walk stops there.
    public static let maxFiles = 20_000
    /// Files and folders a Files-app folder's walk goes through at most.
    public static let maxVisited = 100_000
    /// Folders a WebDAV server's walk lists at most (one request each).
    public static let maxFolders = 5_000
    /// The largest file read as a subtitle file (anything bigger isn't one).
    public static let maxSubtitleBytes = WebDAVClient.maxFileBytes

    public static let videoExtensions: Set<String> = ["mp4", "m4v", "mov", "mkv", "avi", "webm", "ts", "m2ts", "wmv", "flv", "mpg"]

    /// A video by its extension (any case).
    public static func isVideo(_ name: String) -> Bool {
        videoExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// Hidden folders (".git", ".Trash-1000", ".Trashes"), a Synology's thumbnails (`@eaDir`) and recycle bin
    /// (`#recycle`), and the folders put.io's walk skips too (Sample, Subs, Screens…).
    public static func skipsFolder(_ name: String) -> Bool {
        let lowered = name.trimmingCharacters(in: .whitespaces).lowercased()
        return lowered.hasPrefix(".") || lowered == "@eadir" || lowered == "#recycle" || LibraryIndex.isSkippedFolder(name)
    }

    /// Hidden files (macOS's "._" AppleDouble companions among them).
    public static func skipsFile(_ name: String) -> Bool { name.hasPrefix(".") }

    /// A season folder: "Season 01", "S2", "Series 3", "Staffel 1", "Saison 2" or "Specials".
    public static func isSeasonFolder(_ name: String) -> Bool {
        let text = name.trimmingCharacters(in: .whitespaces)
        return text.range(of: #"^(season|series|staffel|saison|s)\s*\d+$|^specials$"#,
                          options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The folder a file's title is taken from: the nearest folder above it that isn't a season folder ("Show" for
    /// "Show/Season 01/E01.mkv"); the folder itself when every one is; nil for a file at the top.
    public static func showFolderName(path: String) -> String? {
        let folders = path.split(separator: "/").dropLast().map(String.init)
        return folders.last { !isSeasonFolder($0) } ?? folders.last
    }
}
