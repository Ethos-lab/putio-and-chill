import Foundation

/// Where a library entry comes from when it isn't put.io (`LibraryEntry.source == nil` means put.io).
public enum EntrySource: Codable, Hashable, Sendable {
    case jellyfin(JellyfinRef)
    case plex(PlexRef)
    case webdav(WebDAVRef)
    /// A file in a Files-app folder or the app's own Documents folder.
    case folder(FolderRef)

    /// The container and codecs the source reports for the original file (what picks the player).
    public var mediaInfo: SourceMediaInfo {
        switch self {
        case let .jellyfin(ref): SourceMediaInfo(container: ref.container, videoCodec: ref.videoCodec, audioCodec: ref.audioCodec)
        case let .plex(ref): SourceMediaInfo(container: ref.container, videoCodec: ref.videoCodec, audioCodec: ref.audioCodec)
        // A plain file: only its extension says what it is.
        case let .webdav(ref): SourceMediaInfo(container: ref.container, videoCodec: nil, audioCodec: nil)
        case let .folder(ref): SourceMediaInfo(container: ref.container, videoCodec: nil, audioCodec: nil)
        }
    }
}

/// What's in a source's original file, as the source names it (lowercase or not; a container may be a list).
public struct SourceMediaInfo: Hashable, Sendable {
    /// e.g. "mkv", "mp4", "mov,mp4,m4a,3gp,3g2,mj2"
    public let container: String?
    /// e.g. "h264", "hevc"
    public let videoCodec: String?
    /// e.g. "aac", "eac3", "dca" (Plex's DTS)
    public let audioCodec: String?

    public init(container: String?, videoCodec: String?, audioCodec: String?) {
        self.container = container; self.videoCodec = videoCodec; self.audioCodec = audioCodec
    }
}

public struct JellyfinRef: Codable, Hashable, Sendable {
    public let serverID: String
    public let itemID: String
    public let mediaSourceID: String?
    /// e.g. "mkv", "mov,mp4,m4a,3gp,3g2,mj2"
    public let container: String?
    /// e.g. "h264", "hevc"
    public let videoCodec: String?
    /// e.g. "aac", "dts"
    public let audioCodec: String?

    public init(serverID: String, itemID: String, mediaSourceID: String? = nil, container: String? = nil,
                videoCodec: String? = nil, audioCodec: String? = nil) {
        self.serverID = serverID; self.itemID = itemID; self.mediaSourceID = mediaSourceID
        self.container = container; self.videoCodec = videoCodec; self.audioCodec = audioCodec
    }
}

public struct PlexRef: Codable, Hashable, Sendable {
    /// The server's `clientIdentifier`.
    public let serverID: String
    public let ratingKey: String
    /// The first `Media`'s first `Part.key` (the original file), e.g. `/library/parts/7001/1760000000/file.mp4`.
    public let partKey: String?
    /// e.g. "mkv", "mp4"
    public let container: String?
    /// e.g. "h264", "hevc"
    public let videoCodec: String?
    /// e.g. "aac", "eac3"
    public let audioCodec: String?

    public init(serverID: String, ratingKey: String, partKey: String? = nil, container: String? = nil,
                videoCodec: String? = nil, audioCodec: String? = nil) {
        self.serverID = serverID; self.ratingKey = ratingKey; self.partKey = partKey
        self.container = container; self.videoCodec = videoCodec; self.audioCodec = audioCodec
    }
}

public struct WebDAVRef: Codable, Hashable, Sendable {
    /// `WebDAVServer.id`.
    public let sourceID: String
    /// Decoded, relative to the server's address, e.g. "/movies/Sintel (2010)/Sintel (2010).mkv".
    public let path: String
    /// `getcontentlength`.
    public let size: Int64?
    /// Subtitle files next to it (`SidecarSubtitles`), paths like `path`'s: found while the server was read.
    public let subtitles: [String]

    public init(sourceID: String, path: String, size: Int64?, subtitles: [String] = []) {
        self.sourceID = sourceID; self.path = path; self.size = size; self.subtitles = subtitles
    }

    private enum CodingKeys: String, CodingKey { case sourceID, path, size, subtitles }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(sourceID: try values.decode(String.self, forKey: .sourceID), path: try values.decode(String.self, forKey: .path),
                  size: try values.decodeIfPresent(Int64.self, forKey: .size),
                  subtitles: try values.decodeIfPresent([String].self, forKey: .subtitles) ?? [])
    }

    /// No `subtitles` key without any (entries saved before they were looked for read the same).
    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(sourceID, forKey: .sourceID)
        try values.encode(path, forKey: .path)
        try values.encodeIfPresent(size, forKey: .size)
        if !subtitles.isEmpty { try values.encode(subtitles, forKey: .subtitles) }
    }

    /// The file's extension, lowercased ("mkv"); nil without one.
    public var container: String? {
        let ext = (path as NSString).pathExtension.lowercased()
        return ext.isEmpty ? nil : ext
    }
}

public struct FolderRef: Codable, Hashable, Sendable {
    /// `FolderRecord.id`, or `FolderSource.documentsID` for the app's Documents folder.
    public let sourceID: String
    /// Below the folder, "/"-separated, no leading slash, e.g. "Shows/Flash Gordon/Season 01/E01.mkv": spelled as on
    /// disk (what opens the file; a decomposed "é" stays decomposed). Only the item's id uses its NFC form.
    public let relativePath: String
    /// The file's size in bytes.
    public let size: Int64?
    /// Subtitle files next to it (`SidecarSubtitles`), relative paths like `relativePath`'s: found while the folder was
    /// read.
    public let subtitles: [String]

    public init(sourceID: String, relativePath: String, size: Int64?, subtitles: [String] = []) {
        self.sourceID = sourceID; self.relativePath = relativePath; self.size = size; self.subtitles = subtitles
    }

    private enum CodingKeys: String, CodingKey { case sourceID, relativePath, size, subtitles }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(sourceID: try values.decode(String.self, forKey: .sourceID),
                  relativePath: try values.decode(String.self, forKey: .relativePath),
                  size: try values.decodeIfPresent(Int64.self, forKey: .size),
                  subtitles: try values.decodeIfPresent([String].self, forKey: .subtitles) ?? [])
    }

    /// No `subtitles` key without any.
    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(sourceID, forKey: .sourceID)
        try values.encode(relativePath, forKey: .relativePath)
        try values.encodeIfPresent(size, forKey: .size)
        if !subtitles.isEmpty { try values.encode(subtitles, forKey: .subtitles) }
    }

    /// The file's extension, lowercased ("mkv"); nil without one.
    public var container: String? {
        let ext = (relativePath as NSString).pathExtension.lowercased()
        return ext.isEmpty ? nil : ext
    }
}
