import AMDBKit

/// How a Plex server is described in Sources.
enum PlexServerText {
    /// What hiding a Plex server does (it's taken out of the library, not just out of sight).
    static let hiddenServersNote = "Hidden servers leave your library; their watch progress comes back from Plex when you show them again."

    /// How it's reached now, or that nothing has answered yet.
    static func connection(_ server: PlexServerRecord) -> String {
        switch server.connectionKind {
        case .local: "Local"
        case .remote: "Remote"
        case .relay: "Relay"
        case nil: "Not connected yet"
        }
    }
}
