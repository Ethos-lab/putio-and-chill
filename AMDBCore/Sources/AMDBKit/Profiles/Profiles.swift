import Foundation
import Observation

/// The profiles of the signed-in put.io account. put.io holds them (`ProfileStore`); each device keeps a local copy
/// so they work while put.io is slow or down, and merges with put.io's on `refresh`. Also knows which one is active
/// on this device and enforces the rules (how many, which names).
@Observable @MainActor
public final class Profiles {
    public static let maxCount = 6
    public static let maxNameLength = 20

    /// Main first, then by creation.
    public private(set) var all: [Profile] = []
    public private(set) var activeID: String?
    public var active: Profile? { activeID.flatMap { id in all.first { $0.id == id } } }
    /// put.io is connected (profiles are stored there).
    public private(set) var isEnabled = false
    /// Photos by profile id (JPEG), from put.io or the local cache.
    public private(set) var photos: [String: Data] = [:]
    /// Last error talking to put.io (shown in the editor), nil when fine.
    public private(set) var problem: String?

    public var canAdd: Bool { all.count < Self.maxCount }

    static let activeKey = "amdb.profile.active"
    static let saveProblem = "Couldn't reach put.io to save profiles."
    static let readProblem = "Couldn't read profiles from put.io."

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let directory: URL?
    @ObservationIgnored private var store: ProfileStore?
    /// The account the local copies belong to (sanitized for file names and keys).
    @ObservationIgnored private var account: String?
    /// Profiles that have been in put.io: only these are dropped when put.io no longer has them (a profile made
    /// offline isn't there yet).
    @ObservationIgnored private var savedIDs: Set<String> = []
    /// The `picture.photoAt` of each cached photo, so a newer one is fetched.
    @ObservationIgnored private var photoAt: [String: Date] = [:]
    /// Bumped by `configure`: work that was waiting on put.io for the previous account is dropped.
    @ObservationIgnored private var generation = 0

    /// `directory`: where local copies are kept (`StorageLocation.directory`); nil = memory only (tests, demo).
    public init(defaults: UserDefaults = .standard, directory: URL?) {
        self.defaults = defaults
        self.directory = directory
    }

    /// put.io connected (a store) or not (nil). Another account: local copies of the old one are dropped.
    public func configure(store: ProfileStore?, account: String?) {
        self.store = store
        isEnabled = store != nil
        guard store != nil else {
            // Signed out: the local files stay for the next sign-in.
            generation += 1
            self.account = nil
            all = []; activeID = nil; photos = [:]; photoAt = [:]; savedIDs = []; problem = nil
            return
        }
        let account = Self.sanitized(account)
        guard account != self.account else { return }
        generation += 1
        self.account = account
        activeID = nil; problem = nil
        loadLocal()
    }

    /// Reads put.io and merges every profile into the local copies. Returns false when put.io couldn't be read.
    @discardableResult public func refresh(now: Date = Date()) async -> Bool {
        guard let store else { return false }
        let generation = generation
        let remote: [Profile]
        do { remote = try await store.list() } catch {
            if generation == self.generation { problem = Self.readProblem }
            return false
        }
        guard generation == self.generation else { return false }
        problem = nil

        let local = Dictionary(all.map { ($0.id, $0) }) { first, _ in first }
        let remoteIDs = Set(remote.map(\.id))
        var merged: [Profile] = []
        var unsent: [Profile] = []
        for profile in remote {
            savedIDs.insert(profile.id)
            guard let mine = local[profile.id] else { merged.append(profile); continue }
            let both = Profile.merged(mine, profile, now: now)
            merged.append(both)
            // A save from here that never reached put.io.
            if mine.updatedAt > profile.updatedAt { unsent.append(both) }
        }
        for profile in all where !remoteIDs.contains(profile.id) {
            if savedIDs.contains(profile.id) {
                // Deleted on another device.
                savedIDs.remove(profile.id)
                removePhoto(of: profile.id)
            } else {
                merged.append(profile)
                unsent.append(profile)
            }
        }
        all = Self.sorted(merged)
        if let activeID, !all.contains(where: { $0.id == activeID }) { self.activeID = nil }
        saveLocal()

        for profile in unsent {
            do { try await store.save(profile) } catch {
                if generation == self.generation { problem = Self.saveProblem }
                continue
            }
            guard generation == self.generation else { return false }
            savedIDs.insert(profile.id)
        }
        saveLocal()
        await fetchPhotos(store: store, generation: generation)
        return true
    }

    /// Replaces the local copy of `profile` (the app captured its current state into it).
    public func keep(_ profile: Profile) {
        if let index = all.firstIndex(where: { $0.id == profile.id }) { all[index] = profile } else { all = Self.sorted(all + [profile]) }
        saveLocal()
    }

    /// Saves the profile to put.io (merging with the local copy first); keeps the merged copy.
    public func save(_ profile: Profile, now: Date = Date()) async {
        guard let store else { return }
        var saving = all.first { $0.id == profile.id }.map { Profile.merged($0, profile, now: now) } ?? profile
        saving.updatedAt = max(saving.updatedAt, now)
        // As put.io will have it (dates to the millisecond), so the next refresh compares like with like.
        saving = (try? ProfileFile.decode(ProfileFile.encode(saving))) ?? saving
        // Kept before the upload, so a refresh meanwhile merges into it rather than being overwritten after.
        keep(saving)
        let generation = generation
        do { try await store.save(saving) } catch {
            if generation == self.generation { problem = Self.saveProblem }
            return
        }
        guard generation == self.generation else { return }
        problem = nil
        savedIDs.insert(saving.id)
        saveLocal()
    }

    /// Makes `id` this device's profile; remembered per put.io account so another account doesn't inherit it.
    public func setActive(_ id: String?) {
        guard id == nil || all.contains(where: { $0.id == id }) else { return }
        activeID = id
        guard let key = activeKey else { return }
        if let id { defaults.set(id, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    /// The profile last active on this device for this account, if it still exists.
    public var rememberedID: String? {
        guard let key = activeKey, let id = defaults.string(forKey: key), all.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    /// A name problem ("Give the profile a name.", "Names can be up to 20 characters.", "There's already a profile
    /// called X.") or nil.
    public func nameProblem(_ name: String, excluding id: String?) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "Give the profile a name." }
        if name.count > Self.maxNameLength { return "Names can be up to \(Self.maxNameLength) characters." }
        if let other = all.first(where: {
            $0.id != id && $0.name.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(name) == .orderedSame
        }) {
            return "There's already a profile called \(other.name)."
        }
        return nil
    }

    /// Keeps and saves a new profile; refused past `maxCount`.
    public func add(_ profile: Profile) async {
        guard canAdd || all.contains(where: { $0.id == profile.id }) else {
            problem = "You can have up to \(Self.maxCount) profiles."
            return
        }
        keep(profile)
        await save(profile)
    }

    /// Removes a profile from put.io, then here (its copy and photo). The main profile can't be deleted.
    public func delete(_ id: String) async {
        guard let store, let profile = all.first(where: { $0.id == id }), !profile.isMain else { return }
        let generation = generation
        do { try await store.delete(profileID: id) } catch {
            // Left in place: put.io still has it, so it would come back on the next refresh anyway.
            if generation == self.generation { problem = Self.saveProblem }
            return
        }
        guard generation == self.generation else { return }
        problem = nil
        all.removeAll { $0.id == id }
        savedIDs.remove(id)
        removePhoto(of: id)
        if activeID == id { setActive(nil) }
        saveLocal()
    }

    /// Sets (or with nil removes) the profile's photo: kept here at once, then sent to put.io with the profile.
    public func setPhoto(_ jpeg: Data?, for id: String, now: Date = Date()) async {
        guard var profile = all.first(where: { $0.id == id }) else { return }
        profile.picture.photoAt = jpeg == nil ? nil : now
        profile.identityAt = now
        if let jpeg { storePhoto(jpeg, of: id, at: now) } else { removePhoto(of: id) }
        keep(profile)
        if let jpeg, let store {
            let generation = generation
            do { try await store.savePhoto(jpeg, profileID: id) } catch {
                if generation == self.generation { problem = Self.saveProblem }
                return
            }
            guard generation == self.generation else { return }
        }
        // A removed photo's file stays in put.io; the profile no longer points to it.
        await save(profile, now: now)
    }

    // MARK: - Photos

    /// Fetches the photos whose `photoAt` is newer than the cached one; drops the ones a profile no longer has.
    private func fetchPhotos(store: ProfileStore, generation: Int) async {
        for profile in all {
            guard let wanted = profile.picture.photoAt else {
                if photos[profile.id] != nil || photoAt[profile.id] != nil { removePhoto(of: profile.id) }
                continue
            }
            if let cached = photoAt[profile.id], cached >= wanted { continue }
            // A photo that can't be fetched now is tried again on the next refresh.
            guard let data = try? await store.photo(profileID: profile.id), generation == self.generation,
                  all.contains(where: { $0.id == profile.id }) else { continue }
            storePhoto(data, of: profile.id, at: wanted)
        }
        saveLocal()
    }

    private func storePhoto(_ jpeg: Data, of id: String, at date: Date) {
        photos[id] = jpeg
        photoAt[id] = date
        if let url = photoURL(id) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? jpeg.write(to: url, options: .atomic)
        }
    }

    private func removePhoto(of id: String) {
        photos[id] = nil
        photoAt[id] = nil
        if let url = photoURL(id) { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: - Local copies

    // The file: { "profiles": [<ProfileFile objects>], "savedIDs": [...], "photoAt": {id: ISO date} }. Profiles go
    // through ProfileFile, so fields a newer build wrote survive here too.

    private func loadLocal() {
        all = []; savedIDs = []; photos = [:]; photoAt = [:]
        guard let url = fileURL, let data = try? Data(contentsOf: url),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        let profiles = (object["profiles"] as? [[String: Any]] ?? []).compactMap { item -> Profile? in
            guard let data = try? JSONSerialization.data(withJSONObject: item) else { return nil }
            return try? ProfileFile.decode(data)
        }
        all = Self.sorted(profiles)
        savedIDs = Set(object["savedIDs"] as? [String] ?? [])
        for (id, text) in object["photoAt"] as? [String: String] ?? [:] {
            guard let date = try? Self.iso8601.parse(text), let url = photoURL(id),
                  let jpeg = try? Data(contentsOf: url) else { continue }
            photos[id] = jpeg
            photoAt[id] = date
        }
    }

    private func saveLocal() {
        guard let url = fileURL else { return }
        let profiles = all.compactMap { profile -> Any? in
            guard let data = try? ProfileFile.encode(profile) else { return nil }
            return try? JSONSerialization.jsonObject(with: data)
        }
        let object: [String: Any] = [
            "profiles": profiles,
            "savedIDs": savedIDs.sorted(),
            "photoAt": photoAt.mapValues { $0.formatted(Self.iso8601) },
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private var fileURL: URL? {
        guard let directory, let account else { return nil }
        return directory.appending(path: "profiles-\(account).json")
    }

    private func photoURL(_ id: String) -> URL? {
        // Ids come from files in put.io; only a plain id is used as a file name.
        guard let directory, Self.sanitized(id) == id else { return nil }
        return directory.appending(path: "profile-photo-\(id).jpg")
    }

    private var activeKey: String? { account.map { "\(Self.activeKey).\($0)" } }

    private static let iso8601 = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// Safe in a file name: anything but letters, digits, `.`, `_` and `-` becomes `_`.
    private static func sanitized(_ text: String?) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let clean = String((text ?? "").map { allowed.contains($0) ? $0 : "_" })
        return clean.isEmpty ? "default" : clean
    }

    private static func sorted(_ profiles: [Profile]) -> [Profile] {
        profiles.sorted {
            if $0.isMain != $1.isMain { return $0.isMain }
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}
