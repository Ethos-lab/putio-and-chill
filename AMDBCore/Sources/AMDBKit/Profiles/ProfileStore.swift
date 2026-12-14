import AMDBCore
import Foundation

/// Profiles as files in a put.io folder: `<id>.json` and `<id>.jpg`. put.io is the only place they live, so
/// every device sees the same ones.
public struct ProfileStore: Sendable {
    public static let folderName = "Putio & Chill Profiles"
    public static let maxPhotoBytes: Int64 = 2_000_000

    private let putio: any PutioService

    public init(putio: any PutioService) { self.putio = putio }

    /// What put.io's profiles folder holds.
    public struct Listing: Sendable {
        public var profiles: [Profile]
        /// Profiles (by the id in the file name) with files of which none could be taken: undecodable, too big,
        /// vanished while read, or holding another profile. Such a profile may exist (a newer format, the main one):
        /// it's neither dropped nor taken for missing.
        public var unreadable: Set<String>
    }

    /// Every profile in put.io (none when the folder doesn't exist).
    public func list() async throws -> [Profile] { try await listing().profiles }

    /// How many profile files are read at once.
    public static let readsAtOnce = 6

    /// How far a listing got: profile files read so far, of how many (first `(0, n)` once the folder is read).
    public typealias ListingProgress = @MainActor @Sendable (_ read: Int, _ total: Int) -> Void

    /// Every profile in put.io, and the ones that couldn't be read. Per profile the newest file that reads wins; only
    /// files older than the winner are deleted, so a copy is never deleted before a newer one has decoded. Profiles are
    /// read a few at a time (`readsAtOnce`). put.io being unreachable throws.
    public func listing(progress: ListingProgress? = nil) async throws -> Listing {
        guard let folder = try await folder() else {
            await progress?(0, 0)
            return Listing(profiles: [], unreadable: [])
        }
        let files = try await putio.listFiles(parentID: folder.id).files
        var groups: [String: [PutioFile]] = [:]
        for file in files where Self.isFile(file, ending: ".json") {
            // A name that doesn't start with a UUID isn't ours (the user may keep other things in the folder).
            guard let id = Self.profileID(of: file.name) else { continue }
            groups[id, default: []].append(file)
        }
        let total = groups.count
        await progress?(0, total)
        var profiles: [Profile] = []
        var unreadable: Set<String> = []
        var extras: [Int64] = []
        try await withThrowingTaskGroup(of: (id: String, read: Profile?, extras: [Int64]).self) { reads in
            var waiting = groups.makeIterator()
            func readNext() -> Bool {
                guard let (id, group) = waiting.next() else { return false }
                reads.addTask { try await read(id, newestFirst: Self.newestFirst(group)) }
                return true
            }
            for _ in 0..<Self.readsAtOnce where !readNext() { break }
            var done = 0
            while let result = try await reads.next() {
                if let profile = result.read { profiles.append(profile) } else { unreadable.insert(result.id) }
                extras += result.extras
                done += 1
                await progress?(done, total)
                _ = readNext()
            }
        }
        if !extras.isEmpty { await deleteSuperseded(extras) }
        return Listing(profiles: profiles, unreadable: unreadable)
    }

    /// One profile's files, newest first: the first that reads is the profile, the ones after it are superseded.
    private func read(_ id: String, newestFirst ordered: [PutioFile]) async throws -> (id: String, read: Profile?, extras: [Int64]) {
        for (index, file) in ordered.enumerated() {
            // A file named for one profile that holds another (copied by hand) is neither's.
            guard let data = try await Self.readable({ try await putio.fileData(id: file.id, maxBytes: ProfileFile.maxBytes) }),
                  let profile = try? ProfileFile.decode(data), profile.id.lowercased() == id else { continue }
            return (id, profile, ordered.dropFirst(index + 1).map(\.id))
        }
        return (id, nil, [])
    }

    /// put.io no longer has the profile a save was told must be there (`save(_:mustExist:)`): deleted elsewhere.
    public struct Gone: Error {}

    /// Uploads the profile, then deletes its older file(s). `mustExist`: the profile was in put.io, so a save finding
    /// no file of it (another device deleted it) throws `Gone` rather than bringing it back. A copy is replaced by
    /// uploading the new one first, so a profile being saved elsewhere always has a file.
    public func save(_ profile: Profile, mustExist: Bool = false) async throws {
        let data = try ProfileFile.encode(profile)
        if mustExist {
            guard let folder = try await folder(),
                  !Self.files(of: profile.id, ending: ".json", in: try await putio.listFiles(parentID: folder.id).files).isEmpty
            else { throw Gone() }
        }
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
        for file in Self.newestFirst(Self.files(of: profileID, ending: ".jpg", in: files)) {
            if let data = try await Self.readable({ try await putio.fileData(id: file.id, maxBytes: Self.maxPhotoBytes) }) { return data }
        }
        return nil
    }

    /// Deletes the profile's photo (every `.jpg` of it), so a removed photo doesn't stay in put.io.
    public func deletePhoto(profileID: String) async throws {
        guard let folder = try await folder() else { return }
        let files = try await putio.listFiles(parentID: folder.id).files
        let ids = Self.files(of: profileID, ending: ".jpg", in: files).map(\.id)
        if !ids.isEmpty { try await putio.deleteFiles(ids: ids) }
    }

    /// Deletes the profile's file and photo.
    public func delete(profileID: String) async throws {
        guard let folder = try await folder() else { return }
        let files = try await putio.listFiles(parentID: folder.id).files
        let ids = (Self.files(of: profileID, ending: ".json", in: files) + Self.files(of: profileID, ending: ".jpg", in: files)).map(\.id)
        if !ids.isEmpty { try await putio.deleteFiles(ids: ids) }
    }

    // MARK: settings.json

    /// put.io has a settings.json, but none of its copies reads (not taken for "none": what it says isn't known).
    public struct UnreadableSettings: Error {}

    /// What put.io's settings.json says: nil when there's none. The newest copy that reads wins, as a whole file (not
    /// part by part: two devices writing different parts at once, the later upload is the file and the other part is
    /// lost); older copies are deleted once it has. Copies that all vanished between the listing and the read (another
    /// device replaced them) are listed again, once. put.io being unreachable throws, and so does a file none of whose
    /// copies reads.
    public func accountSettings() async throws -> AccountSettings? {
        guard let folder = try await folder() else { return nil }
        for attempt in 0..<2 {
            let copies = Self.newestFirst(Self.settingsFiles(in: try await putio.listFiles(parentID: folder.id).files))
            guard !copies.isEmpty else { return nil }
            var vanished = false
            for (index, file) in copies.enumerated() {
                let data: Data
                do {
                    data = try await putio.fileData(id: file.id, maxBytes: AccountSettingsFile.maxBytes)
                } catch let AppError.http(_, status) where status == 404 {
                    vanished = true
                    continue
                } catch AppError.decoding(_, _) {
                    continue
                }
                guard let settings = try? AccountSettingsFile.decode(data) else { continue }
                let older = copies.dropFirst(index + 1).map(\.id)
                if !older.isEmpty { await deleteSuperseded(older) }
                return settings
            }
            if !vanished || attempt == 1 { break }
        }
        throw UnreadableSettings()
    }

    /// Changes settings.json: reads it (none, or none that reads: from nothing), changes it, uploads it, and deletes the
    /// copies older than the upload. Returns what was written. put.io being unreachable throws. The upload replaces the
    /// whole file (newest wins): a part another device wrote meanwhile isn't merged in.
    @discardableResult
    public func updateAccountSettings(_ change: @Sendable (inout AccountSettings) -> Void) async throws -> AccountSettings {
        var settings: AccountSettings
        do { settings = try await accountSettings() ?? AccountSettings() } catch is UnreadableSettings { settings = AccountSettings() }
        change(&settings)
        let data = try AccountSettingsFile.encode(settings)
        let folder = try await folderCreatingIfNeeded()
        let uploaded = try await putio.uploadFile(data, name: AccountSettingsFile.fileName, parentID: folder.id)
        let files = try await putio.listFiles(parentID: folder.id).files
        let stale = Self.settingsFiles(in: files).map(\.id).filter { $0 < uploaded.id }
        if !stale.isEmpty { await deleteSuperseded(stale) }
        return settings
    }

    private static func settingsFiles(in files: [PutioFile]) -> [PutioFile] {
        files.filter { !$0.isFolder && AccountSettingsFile.isCopy($0.name) }
    }

    /// Deletes copies a newer one replaced (best effort). Not left in put.io's trash, where a copy per save would pile
    /// up: put.io's documented `files/delete` has no way to skip the trash (an undocumented `skip_trash` isn't relied
    /// on), so they're removed from the trash right after (`trash/delete`; nothing is there when the trash is off).
    private func deleteSuperseded(_ ids: [Int64]) async {
        guard (try? await putio.deleteFiles(ids: ids)) != nil else { return }
        try? await putio.deleteFromTrash(ids: ids)
    }

    /// The profiles folder; with two (two devices made one at once), the oldest (lowest id), so every device agrees.
    private func folder() async throws -> PutioFile? {
        try await putio.listFiles(parentID: 0).files.filter {
            $0.isFolder && $0.name.caseInsensitiveCompare(Self.folderName) == .orderedSame
        }.min { $0.id < $1.id }
    }

    private func folderCreatingIfNeeded() async throws -> PutioFile {
        if let folder = try await folder() { return folder }
        return try await putio.createFolder(name: Self.folderName, parentID: 0)
    }

    /// Deletes the copies of this profile older than the file just uploaded (put.io ids increase; the listing is
    /// taken after the upload, so a duplicate that put.io renamed is included). A newer copy, uploaded meanwhile by
    /// another device, stays. A failed delete leaves a stale copy that `list` resolves later, so it isn't fatal.
    private func deleteOthers(of id: String, ending suffix: String, keeping keptID: Int64, in folder: PutioFile) async throws {
        let files = try await putio.listFiles(parentID: folder.id).files
        let stale = Self.files(of: id, ending: suffix, in: files).map(\.id).filter { $0 < keptID }
        if !stale.isEmpty { await deleteSuperseded(stale) }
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

    /// Reads a file: nil when it is too big or has vanished (skip it), an error when put.io couldn't be reached.
    private static func readable(_ read: () async throws -> Data) async throws -> Data? {
        do { return try await read() } catch let AppError.decoding(_, _) { return nil } catch let AppError.http(_, status) where status == 404 { return nil }
    }

    /// ISO timestamps compare correctly as strings; put.io ids increase, so a higher id breaks a tie.
    private static func newestFirst(_ files: [PutioFile]) -> [PutioFile] {
        files.sorted {
            let (a, b) = ($0.updatedAt ?? $0.createdAt ?? "", $1.updatedAt ?? $1.createdAt ?? "")
            return a != b ? a > b : $0.id > $1.id
        }
    }
}
