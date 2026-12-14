import Foundation
import Observation

/// The profiles of the signed-in put.io account. put.io holds them (`ProfileStore`); each device keeps a local copy
/// so they work while put.io is slow or down, and merges with put.io's on `refresh`. Also knows which one is active
/// on this device and enforces the rules (which names).
@Observable @MainActor
public final class Profiles {
    public static let maxNameLength = 20
    /// The most profiles an account has (the built-in Guest not counted): Add Profile is hidden at this many.
    nonisolated public static let maxProfiles = 100
    /// Manage Profiles at `maxProfiles`.
    nonisolated public static let fullMessage = "100 profiles is the most."
    /// What Guest's editor says (it has nothing to change).
    nonisolated public static let guestNote = "Guest doesn't keep history. Anyone can watch here without changing your profiles."

    /// Main first, then by creation. The account's own profiles, the ones in put.io: never the built-in Guest.
    public private(set) var all: [Profile] = []
    public private(set) var activeID: String?
    public var active: Profile? { activeID.flatMap { profile(id: $0) } }
    /// The built-in Guest (`Profile.guest`): every account has it, no file in put.io, nothing to save.
    public let guest = Profile.guest()

    /// Who's watching?'s profiles: the account's, then Guest, always last. None while put.io isn't connected.
    public var listed: [Profile] { isEnabled ? all + [guest] : [] }

    /// One of `listed` (Guest too, while put.io is connected).
    public func profile(id: String) -> Profile? {
        if id == Profile.guestID { return isEnabled ? guest : nil }
        return all.first { $0.id == id }
    }

    /// Another profile can be added (`maxProfiles`, Guest not counted).
    public var canAdd: Bool { all.count < Self.maxProfiles }
    /// put.io is connected (profiles are stored there).
    public private(set) var isEnabled = false
    /// Photos by profile id (JPEG), from put.io or the local cache.
    public private(set) var photos: [String: Data] = [:]
    /// Last error talking to put.io (shown in the editor), nil when fine.
    public private(set) var problem: String?
    /// Profiles put.io has files of that the last read couldn't take (`ProfileStore.Listing.unreadable`).
    public private(set) var unreadableInPutio: Set<String> = []

    static let activeKey = "amdb.profile.active"
    static let saveProblem = "Couldn't reach put.io to save profiles."
    static let readProblem = "Couldn't read profiles from put.io."

    /// A profile is gone for good (deleted here or on another device): what the app keeps of it elsewhere goes too.
    @ObservationIgnored var onForget: (@MainActor (String) -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let directory: URL?
    @ObservationIgnored private var store: ProfileStore?
    /// The account the local copies belong to (sanitized for file names and keys).
    @ObservationIgnored private var account: String?
    /// Per profile, the `updatedAt` of the last copy known to be in put.io (uploaded from here, or read there). Only
    /// these profiles are dropped when put.io no longer has them (one made offline isn't there yet), and never when
    /// the local copy changed since (an edit that didn't reach put.io isn't thrown away).
    @ObservationIgnored private var savedAt: [String: Date] = [:]
    /// Saved profiles that one listing of put.io lacked. A second listing without them drops them: one listing can
    /// miss a file (another device uploading a new copy and deleting the old one while it was read).
    @ObservationIgnored private var missingOnce: Set<String> = []
    /// Profiles deleted on this device, and when. An upload that was already on its way, or a device that hadn't
    /// heard yet, can put one back in put.io: it's deleted again rather than brought back. Kept for `deletedFor`.
    @ObservationIgnored private var deletedIDs: [String: Date] = [:]
    /// Deletions waiting on put.io right now (not saved: one the app didn't finish is over, see `refreshOnce`).
    @ObservationIgnored private var deleting: Set<String> = []
    /// Profiles whose photo change (a new photo, or a removal) hasn't reached put.io yet.
    @ObservationIgnored private var photoUnsent: Set<String> = []
    /// The `picture.photoAt` of each cached photo, so another version is fetched.
    @ObservationIgnored private var photoAt: [String: Date] = [:]
    /// Bumped by `configure`: work that was waiting on put.io for the previous account is dropped.
    @ObservationIgnored private var generation = 0
    /// The refresh under way: another call waits for it instead of starting a second one.
    @ObservationIgnored private var running: (generation: Int, task: Task<Bool, Never>)?

    /// How long a deletion on this device is remembered.
    static let deletedFor: TimeInterval = 30 * 86_400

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
            all = []; activeID = nil; problem = nil
            clearState()
            return
        }
        let account = Self.sanitized(account)
        guard account != self.account else { return }
        generation += 1
        self.account = account
        activeID = nil; problem = nil
        loadLocal()
    }

    /// The account the local copies are kept under turned out to be `newAccount` (learned from put.io; until then the
    /// app keys them on what it last knew). Its copies and remembered profile move there, unless that account already
    /// has its own here (signed in before with another token): those are kept, and read.
    public func adopt(account newAccount: String) {
        let new = Self.sanitized(newAccount)
        guard store != nil, let old = account, new != old else { return }
        let oldURL = fileURL
        let oldActive = activeKey
        account = new
        // On `disk`, after the writes before.
        let newExists = fileURL.map { url in Self.disk.sync { FileManager.default.fileExists(atPath: url.path) } } ?? false
        if let oldURL { Self.disk.async { try? FileManager.default.removeItem(at: oldURL) } }
        if newExists {
            let active = activeID
            loadLocal()
            activeID = active.flatMap { id in all.contains { $0.id == id } ? id : nil }
        } else {
            saveLocal()
        }
        if let oldActive, let newActive = activeKey {
            if defaults.string(forKey: newActive) == nil, let id = defaults.string(forKey: oldActive) { defaults.set(id, forKey: newActive) }
            defaults.removeObject(forKey: oldActive)
        }
    }

    /// Reads put.io and merges every profile into the local copies. Returns false when put.io couldn't be read.
    /// One runs at a time: a call while one is under way gets that one's answer. `progress`: the profile files read
    /// so far, of how many (`ProfileStore.listing`; not told when this call joins one under way).
    @discardableResult public func refresh(now: Date = Date(), progress: ProfileStore.ListingProgress? = nil) async -> Bool {
        if let running, running.generation == generation { return await running.task.value }
        let task = Task { await self.refreshOnce(now: now, progress: progress) }
        running = (generation, task)
        let result = await task.value
        if running?.task == task { running = nil }
        return result
    }

    private func refreshOnce(now: Date, progress: ProfileStore.ListingProgress?) async -> Bool {
        guard let store else { return false }
        let generation = generation
        deletedIDs = deletedIDs.filter { now.timeIntervalSince($0.value) < Self.deletedFor }
        // What was known to be in put.io before the listing: a save that lands while it's read isn't in it.
        let savedBefore = savedAt
        let remote: [Profile]
        let unreadable: Set<String>
        do {
            let listing = try await store.listing(progress: progress)
            remote = listing.profiles
            unreadable = listing.unreadable
        } catch {
            if generation == self.generation { problem = Self.readProblem }
            return false
        }
        guard generation == self.generation else { return false }
        problem = nil
        unreadableInPutio = unreadable

        let local = Dictionary(all.map { ($0.id, $0) }) { first, _ in first }
        let remoteIDs = Set(remote.map(\.id))
        var merged: [Profile] = []
        var unsent: [Profile] = []
        var deleteAgain: [String] = []
        // Profiles whose picture put.io's copy won (set later on another device): a photo change owed here is stale.
        var remotePictureWon: Set<String> = []
        for profile in remote {
            // Deleted here; whatever put it back in put.io is undone.
            if deletedIDs[profile.id] != nil {
                deleteAgain.append(profile.id)
                if deleting.contains(profile.id), let mine = local[profile.id] { merged.append(mine) } else { forget(profile.id) }
                continue
            }
            missingOnce.remove(profile.id)
            guard let mine = local[profile.id] else {
                merged.append(profile)
                savedAt[profile.id] = profile.updatedAt
                continue
            }
            if profile.identityAt > mine.identityAt { remotePictureWon.insert(profile.id) }
            let both = Self.asSaved(Profile.merged(mine, profile, now: now))
            merged.append(both)
            if both.sameContent(as: profile) {
                savedAt[profile.id] = max(savedAt[profile.id] ?? .distantPast, both.updatedAt)
            } else {
                // Something here that put.io doesn't have (a save that never reached it, or a part that's newer here).
                unsent.append(both)
            }
        }
        for profile in all where !remoteIDs.contains(profile.id) {
            let id = profile.id
            if unreadable.contains(id) {
                // put.io has it, in a file this build can't read (a newer format, damaged): kept as it is here, and
                // not sent over it.
                missingOnce.remove(id)
                merged.append(profile)
            } else if deletedIDs[id] != nil {
                // Being deleted here: `delete` takes it out. A delete the app didn't finish (put.io no longer has
                // the profile, and the user meant it gone): forgotten here.
                if deleting.contains(id) { merged.append(profile) } else { forget(id) }
            } else if profile.isMain {
                // Never dropped for being missing (a renamed folder lists nothing): sent again.
                missingOnce.remove(id)
                merged.append(profile)
                unsent.append(profile)
            } else if savedAt[id] != savedBefore[id] {
                // Saved while put.io was being read: the listing is older than the save.
                merged.append(profile)
            } else if let known = savedBefore[id], profile.updatedAt <= known {
                if missingOnce.contains(id) {
                    // Deleted on another device (gone from two listings in a row).
                    forget(id)
                } else {
                    missingOnce.insert(id)
                    merged.append(profile)
                }
            } else {
                // Never saved, or changed since the copy put.io had: sent (again).
                missingOnce.remove(id)
                merged.append(profile)
                unsent.append(profile)
            }
        }
        // Two main profiles (two devices made one at once, each finding none): the earliest stays main, the others
        // become normal profiles with their data, sent so every device agrees.
        let demoted = Self.demotedMains(merged)
        if !demoted.isEmpty {
            // The PIN is the main profile's alone: the newest of the demoted ones' moves to the one that stays.
            var carried: KidsPin?
            var carriedUnread: Data?
            for profile in merged where demoted.contains(profile.id) {
                carried = KidsPin.newest(carried, profile.kidsPin)
                carriedUnread = carriedUnread ?? profile.unreadKidsPin
            }
            if let index = merged.firstIndex(where: { $0.isMain && !demoted.contains($0.id) }) {
                var main = merged[index]
                var changed = false
                if let carried, KidsPin.newest(main.kidsPin, carried) == carried, main.kidsPin != carried {
                    main.kidsPin = carried; main.unreadKidsPin = nil; changed = true
                } else if main.kidsPin == nil, main.unreadKidsPin == nil, carried == nil, let carriedUnread {
                    main.unreadKidsPin = carriedUnread; changed = true
                }
                if changed {
                    main.updatedAt = max(main.updatedAt, ProfileFile.rounded(now))
                    merged[index] = main
                    unsent.removeAll { $0.id == main.id }
                    unsent.append(main)
                }
            }
            merged = merged.map { profile in
                guard demoted.contains(profile.id) else { return profile }
                var profile = profile
                profile.isMain = false
                profile.kidsPin = nil
                profile.unreadKidsPin = nil
                profile.updatedAt = max(profile.updatedAt, ProfileFile.rounded(now))
                return profile
            }
            let remoteByID = Dictionary(remote.map { ($0.id, $0) }) { first, _ in first }
            unsent.removeAll { demoted.contains($0.id) }
            unsent += merged.filter { profile in
                demoted.contains(profile.id) && deletedIDs[profile.id] == nil
                    && !(remoteByID[profile.id].map(profile.sameContent(as:)) ?? false)
            }
        }
        // A profile called "Guest" from before the built-in one (not the main or a Kids profile): replaced by it, its
        // file deleted in put.io (put.io keeps it in Trash). Marked deleted here, so a copy that comes back is too.
        for profile in merged where profile.isOldGuest && !demoted.contains(profile.id) {
            deletedIDs[profile.id] = deletedIDs[profile.id] ?? now
            if remoteIDs.contains(profile.id) { deleteAgain.append(profile.id) }
            forget(profile.id)
        }
        merged.removeAll { $0.isOldGuest && !demoted.contains($0.id) }
        unsent.removeAll { profile in !merged.contains { $0.id == profile.id } }
        all = Self.sorted(merged)
        if let activeID, activeID != Profile.guestID, !all.contains(where: { $0.id == activeID }) { self.activeID = nil }
        // An owed photo change is sent only while this device's picture still wins the merge; a newer one set on
        // another device meanwhile wins instead, and `fetchPhotos` brings it here.
        photoUnsent.subtract(remotePictureWon)
        saveLocal()

        for id in deleteAgain { try? await store.delete(profileID: id) }
        guard generation == self.generation else { return false }
        // Photos before the profiles, so a profile isn't sent pointing to a photo put.io doesn't have.
        for id in photoUnsent.sorted() {
            await sendPhoto(of: id, store: store, generation: generation)
            guard generation == self.generation else { return false }
        }
        for profile in unsent where !photoUnsent.contains(profile.id) {
            await upload(profile, store: store, generation: generation)
            guard generation == self.generation else { return false }
        }
        saveLocal()
        await fetchPhotos(store: store, generation: generation)
        return true
    }

    /// Replaces the local copy of `profile` (the app captured its current state into it). Never the built-in Guest.
    public func keep(_ profile: Profile) {
        guard !profile.isGuest else { return }
        if let index = all.firstIndex(where: { $0.id == profile.id }) { all[index] = profile } else { all = Self.sorted(all + [profile]) }
        saveLocal()
    }

    /// Saves the profile to put.io (merging with the local copy first); keeps the merged copy. Returns whether it
    /// reached put.io (false: kept here, sent by a later save or refresh).
    @discardableResult
    public func save(_ profile: Profile, now: Date = Date()) async -> Bool {
        // The built-in Guest has no file.
        guard let store, !profile.isGuest, deletedIDs[profile.id] == nil else { return false }
        let account = generation
        let local = all.first { $0.id == profile.id }
        var saving = local.map { Profile.merged($0, profile, now: now) } ?? profile
        saving.updatedAt = max(saving.updatedAt, now)
        // As put.io will have it (dates to the millisecond), so the next refresh compares like with like. Off the main
        // actor (a large profile takes a while to encode).
        saving = await Self.asSavedOffMain(saving)
        // Signed out or another account meanwhile: not this account's to keep.
        guard account == generation, deletedIDs[profile.id] == nil else { return false }
        // The local copy changed meanwhile (a refresh merged another device's changes): merged in too.
        let latest = all.first { $0.id == profile.id }
        // Dropped meanwhile (deleted on another device): not brought back.
        if local != nil, latest == nil { return false }
        if let latest, latest != local { saving = Self.asSaved(Profile.merged(latest, saving, now: now)) }
        // Kept before the upload, so a refresh meanwhile merges into it rather than being overwritten after.
        keep(saving)
        let generation = generation
        // A photo change still owed: sending it blind could replace a newer photo from another device, so it waits for
        // the next refresh (which checks put.io's copy first), and so does the profile (not sent pointing to a photo
        // put.io doesn't have).
        guard !photoUnsent.contains(saving.id) else { return false }
        let sent = await upload(saving, store: store, generation: generation)
        if sent { problem = nil }
        if generation == self.generation { saveLocal() }
        return sent
    }

    /// Uploads a copy of a profile and records it as being in put.io. A profile deleted here while the upload was on
    /// its way is deleted from put.io again (best effort; `refresh` retries). False when it didn't stay in put.io.
    @discardableResult
    private func upload(_ profile: Profile, store: ProfileStore, generation: Int) async -> Bool {
        // Once in put.io, a profile missing there was deleted on another device: not brought back. (The main profile
        // can't be deleted: a folder that lists nothing just gets it again.)
        let mustExist = savedAt[profile.id] != nil && !profile.isMain
        do { try await store.save(profile, mustExist: mustExist) } catch is ProfileStore.Gone {
            if generation == self.generation { deletedElsewhere(profile.id) }
            return false
        } catch {
            if generation == self.generation { problem = Self.saveProblem }
            return false
        }
        guard generation == self.generation else { return false }
        guard deletedIDs[profile.id] == nil, all.contains(where: { $0.id == profile.id }) else {
            try? await store.delete(profileID: profile.id)
            return false
        }
        savedAt[profile.id] = max(savedAt[profile.id] ?? .distantPast, profile.updatedAt)
        missingOnce.remove(profile.id)
        return true
    }

    /// Makes `id` this device's profile; remembered per put.io account so another account doesn't inherit it.
    /// `remember: false`: in use without being picked (Who's watching? still asks at the next launch). Guest is never
    /// remembered: picked, the next launch asks Who's watching? again.
    public func setActive(_ id: String?, remember: Bool = true) {
        guard id == nil || profile(id: id!) != nil else { return }
        activeID = id
        guard remember, let key = activeKey else { return }
        if let id, id != Profile.guestID { defaults.set(id, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    /// The profile last active on this device for this account, if it still exists.
    public var rememberedID: String? {
        guard let key = activeKey, let id = defaults.string(forKey: key), all.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    /// A name problem ("Give the profile a name.", "Names can be up to 20 characters.", "There's already a profile
    /// called X.") or nil. "Guest" is the built-in Guest's (a profile that already has it, the main one named after a
    /// put.io username, keeps it).
    public func nameProblem(_ name: String, excluding id: String?) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "Give the profile a name." }
        if name.count > Self.maxNameLength { return "Names can be up to \(Self.maxNameLength) characters." }
        if Profile.isGuestName(name), !(id.flatMap { id in all.first { $0.id == id } }.map { Profile.isGuestName($0.name) } ?? false) {
            return "There's already a profile called \(Profile.guestName)."
        }
        if let other = all.first(where: {
            $0.id != id && $0.name.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(name) == .orderedSame
        }) {
            return "There's already a profile called \(other.name)."
        }
        return nil
    }

    /// Keeps and saves a new profile, up to `maxProfiles` (Guest not counted). False when it wasn't added (that many
    /// already, or the built-in Guest).
    @discardableResult
    public func add(_ profile: Profile) async -> Bool {
        guard !profile.isGuest else { return false }
        guard canAdd || all.contains(where: { $0.id == profile.id }) else {
            // Full (another device may have filled it while the editor was open): the editor says so.
            problem = Self.fullMessage
            return false
        }
        keep(profile)
        await save(profile)
        return true
    }

    /// Removes a profile from put.io, then here (its copy and photo). The main profile can't be deleted, nor Guest
    /// (it isn't one of `all`).
    public func delete(_ id: String, now: Date = Date()) async {
        guard let store, let profile = all.first(where: { $0.id == id }), !profile.isMain, !deleting.contains(id) else { return }
        let generation = generation
        // Marked first: an upload of it that lands meanwhile is undone rather than recorded. One the app didn't finish
        // (still listed in `deletedIDs`) can be tried again.
        deletedIDs[id] = deletedIDs[id] ?? now
        deleting.insert(id)
        defer { deleting.remove(id) }
        saveLocal()
        do { try await store.delete(profileID: id) } catch {
            // Left in place: put.io still has it, so it would come back on the next refresh anyway.
            guard generation == self.generation else { return }
            deletedIDs[id] = nil
            saveLocal()
            problem = Self.saveProblem
            return
        }
        guard generation == self.generation else { return }
        problem = nil
        all.removeAll { $0.id == id }
        forget(id)
        if activeID == id { setActive(nil) }
        saveLocal()
    }

    /// Sets (or with nil removes) the profile's photo: kept here at once, then sent to put.io (or deleted there),
    /// then the profile. A change that can't be sent now is sent by the next `refresh` or save of the profile.
    public func setPhoto(_ jpeg: Data?, for id: String, now: Date = Date()) async {
        guard var profile = all.first(where: { $0.id == id }) else { return }
        // To the millisecond, as the profile file will carry it, so the cached photo's date matches it.
        let now = ProfileFile.rounded(now)
        profile.picture.photoAt = jpeg == nil ? nil : now
        profile.identityAt = now
        if let jpeg { storePhoto(jpeg, of: id, at: now) } else { removePhoto(of: id) }
        photoUnsent.insert(id)
        keep(profile)
        guard let store else { return }
        guard await sendPhoto(of: id, store: store, generation: generation) else { return }
        await save(profile, now: now)
    }

    /// Deleted on another device: gone here too (the app falls back from it if it held it).
    private func deletedElsewhere(_ id: String) {
        all.removeAll { $0.id == id }
        forget(id)
        if activeID == id { setActive(nil) }
        saveLocal()
    }

    // MARK: - Photos

    /// Sends the photo change owed for `id`: uploads the cached photo, or deletes put.io's when the profile has none.
    /// True when nothing is owed any more.
    @discardableResult
    private func sendPhoto(of id: String, store: ProfileStore, generation: Int) async -> Bool {
        guard let profile = all.first(where: { $0.id == id }), deletedIDs[id] == nil else {
            photoUnsent.remove(id); saveLocal()
            return true
        }
        let jpeg = photos[id]
        guard jpeg != nil || profile.picture.photoAt == nil else {
            // The cached photo is gone (nothing to send); the next refresh fetches put.io's.
            photoUnsent.remove(id); saveLocal()
            return true
        }
        do {
            if let jpeg { try await store.savePhoto(jpeg, profileID: id) } else { try await store.deletePhoto(profileID: id) }
        } catch {
            if generation == self.generation { problem = Self.saveProblem }
            return false
        }
        guard generation == self.generation else { return false }
        // Another photo set meanwhile is still owed (its own send clears it).
        guard photos[id] == jpeg else { return false }
        photoUnsent.remove(id)
        saveLocal()
        return true
    }

    /// Fetches the photos whose `photoAt` differs from the cached one; drops the ones a profile no longer has.
    private func fetchPhotos(store: ProfileStore, generation: Int) async {
        for profile in all where !photoUnsent.contains(profile.id) {
            guard let wanted = profile.picture.photoAt else {
                if photos[profile.id] != nil || photoAt[profile.id] != nil { removePhoto(of: profile.id) }
                continue
            }
            // Another version than the cached one (newer, or an older one that won the merge) is fetched.
            if photoAt[profile.id] == wanted { continue }
            // A photo that can't be fetched now is tried again on the next refresh.
            guard let data = try? await store.photo(profileID: profile.id), generation == self.generation,
                  all.contains(where: { $0.id == profile.id }), !photoUnsent.contains(profile.id) else { continue }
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

    /// A profile gone for good (deleted here or elsewhere): its photo and bookkeeping go too.
    private func forget(_ id: String) {
        savedAt[id] = nil
        missingOnce.remove(id)
        photoUnsent.remove(id)
        removePhoto(of: id)
        onForget?(id)
    }

    private func clearState() {
        photos = [:]; photoAt = [:]; savedAt = [:]; missingOnce = []; deletedIDs = [:]; deleting = []; photoUnsent = []
    }

    // The file: { "profiles": [<ProfileFile objects>], "savedAt": {id: ISO date}, "missingOnce": [...],
    // "deletedIDs": {id: ISO date}, "photoUnsent": [...], "photoAt": {id: ISO date} }. Profiles go through
    // ProfileFile, so fields a newer build wrote survive here too.

    /// Local files are written in order on this queue, off the main actor (encoding every profile takes a while); a
    /// read waits for the writes before it.
    private static let disk = DispatchQueue(label: "Profiles.local", qos: .utility)

    private func loadLocal() {
        all = []
        clearState()
        guard let url = fileURL, let data = Self.disk.sync(execute: { try? Data(contentsOf: url) }),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        let profiles = (object["profiles"] as? [[String: Any]] ?? []).compactMap { item -> Profile? in
            guard let data = try? JSONSerialization.data(withJSONObject: item) else { return nil }
            return try? ProfileFile.decode(data)
        }
        all = Self.sorted(profiles)
        savedAt = Self.dates(object["savedAt"])
        missingOnce = Set(object["missingOnce"] as? [String] ?? [])
        deletedIDs = Self.dates(object["deletedIDs"])
        // An old "Guest" kept here (`Profile.isOldGuest`): the built-in one replaces it; the next refresh deletes its file.
        for profile in all where profile.isOldGuest { deletedIDs[profile.id] = deletedIDs[profile.id] ?? Date() }
        all.removeAll(where: \.isOldGuest)
        photoUnsent = Set(object["photoUnsent"] as? [String] ?? [])
        for (id, date) in Self.dates(object["photoAt"]) {
            guard let url = photoURL(id), let jpeg = try? Data(contentsOf: url) else { continue }
            photos[id] = jpeg
            photoAt[id] = date
        }
    }

    private func saveLocal() {
        guard let url = fileURL else { return }
        // Copies of the state now; encoded and written on `disk`.
        let (all, savedAt, missingOnce, deletedIDs, photoUnsent, photoAt) = (all, savedAt, missingOnce, deletedIDs, photoUnsent, photoAt)
        Self.disk.async {
            let profiles = all.compactMap { profile -> Any? in
                guard let data = try? ProfileFile.encode(profile) else { return nil }
                return try? JSONSerialization.jsonObject(with: data)
            }
            let object: [String: Any] = [
                "profiles": profiles,
                "savedAt": savedAt.mapValues(ProfileFile.string(from:)),
                "missingOnce": missingOnce.sorted(),
                "deletedIDs": deletedIDs.mapValues(ProfileFile.string(from:)),
                "photoUnsent": photoUnsent.sorted(),
                "photoAt": photoAt.mapValues(ProfileFile.string(from:)),
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func dates(_ value: Any?) -> [String: Date] {
        (value as? [String: String] ?? [:]).compactMapValues(ProfileFile.date(from:))
    }

    /// The profile as put.io will have it after a save (dates to the millisecond).
    nonisolated static func asSaved(_ profile: Profile) -> Profile {
        (try? ProfileFile.decode(ProfileFile.encode(profile))) ?? profile
    }

    /// `asSaved`, off the main actor.
    nonisolated static func asSavedOffMain(_ profile: Profile) async -> Profile {
        await Task.detached(priority: .utility) { asSaved(profile) }.value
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

    /// Safe in a file name: anything but letters, digits, `.`, `_` and `-` becomes `_`.
    private static func sanitized(_ text: String?) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let clean = String((text ?? "").map { allowed.contains($0) ? $0 : "_" })
        return clean.isEmpty ? "default" : clean
    }

    /// The main profiles past the first (earliest made, then lowest id): the ones that stop being main.
    static func demotedMains(_ profiles: [Profile]) -> Set<String> {
        let mains = profiles.filter(\.isMain).sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        return Set(mains.dropFirst().map(\.id))
    }

    private static func sorted(_ profiles: [Profile]) -> [Profile] {
        profiles.sorted {
            if $0.isMain != $1.isMain { return $0.isMain }
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}
