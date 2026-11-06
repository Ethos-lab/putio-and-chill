import AMDBKit
import SwiftUI

/// How each kind of library looks on the welcome flow's cards: generic symbols, never the services' logos.
enum LibraryLook {
    static func name(_ kind: LibraryKind) -> String {
        switch kind {
        case .putio: "put.io"
        case .plex: "Plex"
        case .jellyfin: "Jellyfin"
        case .webdav: "WebDAV"
        case .folder: "Folder"
        }
    }

    static func line(_ kind: LibraryKind) -> String {
        switch kind {
        case .putio: "Cloud downloads"
        case .plex: "Your Plex servers"
        case .jellyfin: "Your Jellyfin server"
        case .webdav: "A NAS or computer"
        case .folder: "Files, SMB, USB, iCloud"
        }
    }

    static func symbol(_ kind: LibraryKind) -> String {
        switch kind {
        case .putio: "icloud.and.arrow.down"
        case .plex: "play.rectangle.on.rectangle"
        case .jellyfin: "server.rack"
        case .webdav: "externaldrive.connected.to.line.below"
        case .folder: "folder"
        }
    }

    static func tint(_ kind: LibraryKind) -> Color {
        switch kind {
        case .putio: .cyan
        case .plex: .orange
        case .jellyfin: .purple
        case .webdav: .indigo
        case .folder: .blue
        }
    }
}
