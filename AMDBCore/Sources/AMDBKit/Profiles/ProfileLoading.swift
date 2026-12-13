import Foundation

/// The first read of put.io's profiles (`AppModel.startProfiles`), as "Getting your profiles…" shows it.
public enum ProfileLoading: Equatable, Sendable {
    /// Not started (or put.io isn't connected).
    case idle
    /// Under way: 0…1.
    case loading(progress: Double)
    /// The profiles couldn't be read and this device has none of its own to show: "Couldn't load your profiles."
    case failed
    /// Read (or this device's copies stand in): Who's watching? or Home.
    case ready
}

/// How far a start of profiles got: the library's saved copy, put.io's account, the profiles folder, then each profile
/// file. A share each for the first three, most for the files, the last bit once a profile is in place; so the bar
/// only goes forward, whatever the number of files.
struct ProfileLoadingSteps: Equatable, Sendable {
    var library = false
    var account = false
    /// Profile files in put.io's folder (nil: not read yet).
    private(set) var files: Int?
    private(set) var filesRead = 0
    /// Everything's in place.
    var done = false

    mutating func listed(files: Int) { read(0, of: files) }

    mutating func read(_ read: Int, of total: Int) {
        files = max(0, total)
        filesRead = max(filesRead, min(read, max(0, total)))
    }

    var progress: Double {
        if done { return 1 }
        var value = 0.0
        if library { value += 0.1 }
        if account { value += 0.1 }
        if let files {
            value += 0.1
            value += files == 0 ? 0.6 : 0.6 * Double(filesRead) / Double(files)
        }
        return value
    }
}
