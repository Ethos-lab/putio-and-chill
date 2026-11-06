import Foundation

/// A kind of library the welcome flow offers to add.
public enum LibraryKind: String, CaseIterable, Sendable, Identifiable {
    case putio, plex, jellyfin, webdav, folder
    public var id: String { rawValue }
}

/// One card of the welcome flow: added or not, and who or how many when added.
public struct LibraryChoice: Identifiable, Equatable, Sendable {
    public let kind: LibraryKind
    public let isAdded: Bool
    /// The account or server name, "2 servers" / "3 folders", or "Connected"; nil when not added.
    public let detail: String?
    public var id: String { kind.rawValue }

    public init(kind: LibraryKind, isAdded: Bool, detail: String?) {
        self.kind = kind; self.isAdded = isAdded; self.detail = detail
    }
}

public enum LibraryChoices {
    /// `putio`: the account's name ("" while it's being read), nil when put.io isn't connected. `plex`: the Plex
    /// account's name. The others: the names of what was added. Folders only where the Files app exists.
    public static func make(putio: String?, plex: String?, jellyfin: [String], webdav: [String], folders: [String],
                            includeFolders: Bool) -> [LibraryChoice] {
        func single(_ kind: LibraryKind, _ name: String?) -> LibraryChoice {
            guard let name else { return LibraryChoice(kind: kind, isAdded: false, detail: nil) }
            return LibraryChoice(kind: kind, isAdded: true, detail: name.isEmpty ? "Connected" : name)
        }
        func many(_ kind: LibraryKind, _ names: [String], _ noun: String) -> LibraryChoice {
            switch names.count {
            case 0: LibraryChoice(kind: kind, isAdded: false, detail: nil)
            case 1: LibraryChoice(kind: kind, isAdded: true, detail: names[0])
            default: LibraryChoice(kind: kind, isAdded: true, detail: "\(names.count) \(noun)")
            }
        }
        var choices = [single(.putio, putio), single(.plex, plex), many(.jellyfin, jellyfin, "servers"),
                       many(.webdav, webdav, "servers")]
        if includeFolders { choices.append(many(.folder, folders, "folders")) }
        return choices
    }
}

public extension AppModel {
    /// The welcome flow's cards for this app's state. `putioName`: put.io's account name once it's been read.
    func libraryChoices(putioName: String?, includeFolders: Bool) -> [LibraryChoice] {
        LibraryChoices.make(putio: putio == nil ? nil : (putioName ?? ""), plex: registry.plexAccount?.username,
                            jellyfin: registry.servers.map(\.name), webdav: registry.webdavServers.map(\.name),
                            folders: registry.folders.map(\.name), includeFolders: includeFolders)
    }
}
