import AMDBCore
import Foundation

/// Profiles as files in a put.io folder: `<id>.json` and `<id>.jpg`. put.io is the only place they live, so
/// every device sees the same ones.
public struct ProfileStore: Sendable {
    public static let folderName = "Putio & Chill Profiles"
    public static let maxPhotoBytes: Int64 = 2_000_000

    private let putio: any PutioService

    public init(putio: any PutioService) { self.putio = putio }

    /// Every profile in put.io (none when the folder doesn't exist). Two files for one profile: the newest is read
    /// and the others are deleted. Unreadable files are skipped.
    public func list() async throws -> [Profile] {
        guard let folder = try await folder() else { return [] }
        let files = try await putio.listFiles(parentID: folder.id).files
        var groups: [String: [PutioFile]] = [:]
        for file in files where Self.isFile(file, ending: ".json") {
            // A name that doesn't start with a UUID isn't ours (the user may keep other things in the folder).
            guard let id = Self.profileID(of: file.name) else { continue }
            groups[id, default: []].append(file)
        }
        var profiles: [Profile] = []
        var extras: [Int64] = []
        for group in groups.values {
            let newest = Self.newestFirst(group)
            extras += newest.dropFirst().map(\.id)
            // One bad file shouldn't hide everyone else's profile.
            guard let data = try? await putio.fileData(id: newest[0].id, maxBytes: ProfileFile.maxBytes),
                  let profile = try? ProfileFile.decode(data) else { continue }
            profiles.append(profile)
        }
        if !extras.isEmpty { try? await putio.deleteFiles(ids: extras) }
        return profiles
    }

    /// Uploads the profile, then deletes its older file(s).
    public func save(_ profile: Profile) async throws {
        let data = try ProfileFile.encode(profile)
        let folder = try await folderCreatingIfNeeded()
        let uploaded = try await putio.uploadFile(data, name: "\(profile.id).json", parentID: folder.id)
        try await deleteOthers(of: profile.id, ending: ".json", keeping: uploaded.id, in: folder)
    }

    public func savePhoto(_ jpeg: Data, profileID: String) async throws {
        let folder = try await folderCreatingIfNeeded()
        let uploaded = try await putio.uploadFile(jpeg, name: "\(profileID).jpg", parentID: folder.id)
        try await deleteOthers(of: profileID, ending: ".jpg", keeping: uploaded.id, in: folder)
    }

    public func photo(profileID: String) async throws -> Data? {
        guard let folder = try await folder() else { return nil }
        let files = try await putio.listFiles(parentID: folder.id).files
        guard let newest = Self.newestFirst(Self.files(of: profileID, ending: ".jpg", in: files)).first else { return nil }
        return try await putio.fileData(id: newest.id, maxBytes: Self.maxPhotoBytes)
    }

    /// Deletes the profile's file and photo.
    public func delete(profileID: String) async throws {
        guard let folder = try await folder() else { return }
        let files = try await putio.listFiles(parentID: folder.id).files
        let ids = (Self.files(of: profileID, ending: ".json", in: files) + Self.files(of: profileID, ending: ".jpg", in: files)).map(\.id)
        if !ids.isEmpty { try await putio.deleteFiles(ids: ids) }
    }

    private func folder() async throws -> PutioFile? {
        try await putio.listFiles(parentID: 0).files.first {
            $0.isFolder && $0.name.caseInsensitiveCompare(Self.folderName) == .orderedSame
        }
    }

    private func folderCreatingIfNeeded() async throws -> PutioFile {
        if let folder = try await folder() { return folder }
        return try await putio.createFolder(name: Self.folderName, parentID: 0)
    }

    /// Deletes the other files of this profile (the listing is taken after the upload, so a duplicate that put.io
    /// renamed is included). A failed delete leaves a stale copy that `list` resolves later, so it isn't fatal.
    private func deleteOthers(of id: String, ending suffix: String, keeping keptID: Int64, in folder: PutioFile) async throws {
        let files = try await putio.listFiles(parentID: folder.id).files
        let stale = Self.files(of: id, ending: suffix, in: files).map(\.id).filter { $0 != keptID }
        if !stale.isEmpty { try? await putio.deleteFiles(ids: stale) }
    }

    private static func isFile(_ file: PutioFile, ending suffix: String) -> Bool {
        !file.isFolder && file.name.lowercased().hasSuffix(suffix)
    }

    private static func files(of id: String, ending suffix: String, in files: [PutioFile]) -> [PutioFile] {
        files.filter { isFile($0, ending: suffix) && profileID(of: $0.name) == id.lowercased() }
    }

    /// The lowercase UUID a file name starts with, when it does.
    private static func profileID(of name: String) -> String? {
        let prefix = String(name.prefix(36))
        return UUID(uuidString: prefix) == nil ? nil : prefix.lowercased()
    }

    /// ISO timestamps compare correctly as strings.
    private static func newestFirst(_ files: [PutioFile]) -> [PutioFile] {
        files.sorted { ($0.updatedAt ?? $0.createdAt ?? "") > ($1.updatedAt ?? $1.createdAt ?? "") }
    }
}
