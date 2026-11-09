import AMDBCore
import Foundation

/// What the app showed when its state last went into the applied profile's local copy. A capture compares with it to
/// tell what changed here (a show followed, a setting) from what another device changed in the profile meanwhile, so
/// this device's older view never undoes a newer change made elsewhere.
struct ProfileBaseline {
    var id: String
    var followed: [SavedTitle]
    /// nil: whatever the app has counts as unchanged (the profile's are kept).
    var settings: PersonalSettings?
    var recentSearches: [String]?

    init(id: String, followed: [SavedTitle], settings: PersonalSettings?, recentSearches: [String]?) {
        self.id = id; self.followed = followed; self.settings = settings; self.recentSearches = recentSearches
    }

    init(_ profile: Profile) {
        self.init(id: profile.id, followed: MyListLog.titles(profile.followed), settings: profile.settings,
                  recentSearches: profile.recentSearches)
    }
}

/// Profiles in the app: the active profile's watch state, lists, personal settings and IMDb link are the app's
/// (`apply`), and what changes here goes back into it (`captureProfile`, saved by the 30-second check). The main
/// profile is the app as it was before profiles: it keeps put.io's and the servers' watch state and the shared
/// iCloud Keychain items; another profile has its own items and never reads or writes put.io's positions.
extension AppModel {
    /// Which profile the app holds, of which account: `["account": …, "id": …, "isMain": …]`.
    static let appliedRecordKey = "amdb.profile.appliedRecord"
    /// Per put.io token (hashed): the account its profiles are kept under, once put.io said which it is.
    static let accountForTokenKey = "amdb.profile.accountForToken"
    /// Set while a profile is being applied: the app quitting before it finished leaves half one profile's state, half
    /// another's, so the next launch starts clean (`resetStaleProfileAtLaunch`).
    static let applyPendingKey = "amdb.profile.applyPending"

    /// "Who's watching?" should show: on Apple TV while 2+ profiles and none picked this launch; on iPhone, iPad and
    /// Mac while 2+ profiles and none was ever picked on this device. Also when the active profile went away.
    public var needsPicker: Bool {
        profilesStarted && profiles.isEnabled && profiles.all.count > 1 && (!profilePicked || profiles.activeID == nil)
    }

    /// The IMDb watchlist link in use: the active profile's for a profile other than the main one, else the token.
    public var imdbLink: String? {
        guard !appliedIsMain, appliedProfileID != nil else { return tokens.read(.imdb) }
        return appliedOtherProfile?.imdbLink
    }

    /// The applied profile when it isn't the main one.
    var appliedOtherProfile: Profile? {
        guard !appliedIsMain, let id = appliedProfileID else { return nil }
        return profiles.all.first { $0.id == id }
    }

    /// The person's state as it is now, in the active profile (or a new main profile).
    public func captureProfile(into profile: Profile, now: Date = Date()) async -> Profile {
        await capture(into: profile, baseline: profileBaseline, now: now)?.profile ?? profile
    }

    /// Makes `profile` the app's: its watch state, personal settings, lists, IMDb link.
    public func apply(_ profile: Profile) async {
        let generation = applyNow(profile)
        await finishApplying(profile, generation: generation)
    }

    /// Captures the active profile, then applies `id`'s and remembers it. Callers must not switch while a player is
    /// open: its positions would land in the next profile.
    public func switchProfile(to id: String) async {
        guard profiles.all.contains(where: { $0.id == id }) else { return }
        profilePicked = true
        // Kept here at once; uploaded after the switch, so the next profile doesn't wait for put.io.
        let previous = await keepActiveProfileIfChanged(now: Date())
        // The main profile's positions put.io wasn't sent yet: sent (in the background) before another profile's
        // replace them here.
        if appliedIsMain, appliedProfileID != id { sendPendingInBackground() }
        guard let target = profiles.all.first(where: { $0.id == id }) else { return }
        await apply(target)
        // Not recorded as the applied profile's save: that's the new profile now.
        if let previous { Task { await profiles.save(previous) } }
    }

    /// Reads put.io's profiles; the first time (none anywhere) makes the main profile from today's data. Picks the
    /// remembered profile (or main) on iPhone/iPad/Mac; on TV the picker decides (`needsPicker`). Safe to call again:
    /// a start under way is waited for, and a finished one isn't repeated until put.io changes.
    public func startProfiles(now: Date = Date()) async {
        if let running = profilesStart {
            await running.value
            return
        }
        guard !profilesStarted, putio != nil, profiles.isEnabled else { return }
        let task = Task { await self.startProfilesOnce(now: now) }
        profilesStart = task
        await task.value
        if profilesStart == task { profilesStart = nil }
    }

    /// Saves the active profile when it changed since the last save (the 30-second check, leaving, player closed).
    public func saveActiveProfileIfChanged(now: Date = Date()) async {
        let account = profilesAccountGeneration
        guard let kept = await keepActiveProfileIfChanged(now: now) else { return }
        let sent = await profiles.save(kept, now: now)
        // Not sent (put.io unreachable): the next check tries again.
        if sent, account == profilesAccountGeneration, appliedProfileID == kept.id {
            lastSavedProfile = profiles.all.first { $0.id == kept.id }
        }
    }

    /// Captures the applied profile into its local copy when it changed since its last save; returns that copy to
    /// upload (nil: nothing new).
    func keepActiveProfileIfChanged(now: Date) async -> Profile? {
        guard profiles.isEnabled, let id = appliedProfileID, let local = profiles.all.first(where: { $0.id == id }) else { return nil }
        let account = profilesAccountGeneration
        guard let (current, seen) = await capture(into: local, baseline: profileBaseline, now: now),
              account == profilesAccountGeneration, appliedProfileID == id,
              !current.sameContent(as: lastSavedProfile ?? local) else { return nil }
        // A refresh during the capture may have merged another device's changes into the local copy: kept too.
        let latest = profiles.all.first { $0.id == id } ?? local
        let kept = latest == local ? current : Profiles.asSaved(Profile.merged(latest, current, now: now))
        profiles.keep(kept)
        profileBaseline = seen
        return kept
    }

    /// The main profile's positions put.io wasn't sent yet, sent without waiting (another profile's replace them).
    private func sendPendingInBackground() {
        let pending = library.pendingPositions
        guard let putio, !pending.isEmpty else { return }
        Task.detached {
            for item in pending { try? await LibraryIndex.send(item.seconds, fileID: item.fileID, to: putio) }
        }
    }

    // MARK: - Capture

    /// The app's state merged into `profile`, and what the app showed (the next baseline). Nil when a profile was
    /// being applied meanwhile (the app's state was half one profile's, half another's).
    func capture(into profile: Profile, baseline: ProfileBaseline?, now: Date) async -> (profile: Profile, seen: ProfileBaseline)? {
        guard applyingProfile == 0 else { return nil }
        let generation = profileGeneration
        let snapshot = await store.snapshot
        guard generation == profileGeneration, applyingProfile == 0 else { return nil }
        return captureNow(into: profile, baseline: baseline, now: now, followed: snapshot.followedShows,
                          searches: snapshot.recentSearches, subtitleChoices: snapshot.subtitleChoices)
    }

    /// The capture, with the lists the local store holds passed in (nil: not known here, the profile's are kept).
    func captureNow(into profile: Profile, baseline: ProfileBaseline?, now: Date, followed: [SavedTitle]?,
                    searches: [String]?, subtitleChoices: [Int64: SubtitleChoice]?) -> (profile: Profile, seen: ProfileBaseline) {
        // To the millisecond, as the file has it: a capture with nothing new compares equal to the saved copy.
        let now = ProfileFile.rounded(now)
        let base = baseline?.id == profile.id ? baseline : nil
        var mine = profile
        mine.watch = library.exportWatchState()
        mine.watch.log = watchLog.entries

        let personal = settings.personal
        if personal != profile.settings, base == nil || base?.settings.map({ $0 != personal }) == true {
            mine.settings = personal
            mine.settingsAt = now
        }
        mine.myList = myList.changes()

        // Followed shows are a plain list here: what was followed or unfollowed since the baseline becomes dated
        // changes, so a show followed on another device meanwhile isn't removed for not being here.
        let before = base?.followed ?? MyListLog.titles(profile.followed)
        let followedHere = followed ?? before
        let hereIDs = Set(followedHere.map(\.id))
        let beforeIDs = Set(before.map(\.id))
        let follows = followedHere.filter { !beforeIDs.contains($0.id) }.map { MyListChange(title: $0, at: now, removed: false) }
        let unfollows = before.filter { !hereIDs.contains($0.id) }.map { MyListChange(title: $0, at: now, removed: true) }
        mine.followed = MyListLog.merged(profile.followed, follows + unfollows, now: now)

        let searchedHere = searches.map { searches in
            searches != profile.recentSearches && (base == nil || base?.recentSearches.map { $0 != searches } == true)
        } ?? false
        mine.recentSearches = searchedHere ? searches ?? [] : profile.recentSearches
        // Per file this device's pick wins (a pick changed elsewhere meanwhile is overwritten by an older one here).
        mine.subtitleChoices = profile.subtitleChoices.merging(subtitleChoices ?? [:]) { _, here in here }

        mine.updatedAt = profile.updatedAt
        var result = Profile.merged(profile, mine, now: now)
        // `merged` takes these from the newer copy; here the app's are the newer ones.
        result.recentSearches = mine.recentSearches
        result.subtitleChoices = mine.subtitleChoices
        result = Profiles.asSaved(result)
        if !result.sameContent(as: profile) { result.updatedAt = max(now, profile.updatedAt) }
        let seen = ProfileBaseline(id: profile.id, followed: followedHere, settings: personal,
                                   recentSearches: searches ?? base?.recentSearches ?? profile.recentSearches)
        return (result, seen)
    }

    // MARK: - Apply

    /// The part of applying that can't wait: watch state, settings, which Keychain items are used. Returns the
    /// generation `finishApplying` checks (another profile applied meanwhile wins).
    /// - Parameter remember: `false` leaves the remembered pick alone (falling back to the main profile at sign-out:
    ///   the next sign-in to that account goes back to the profile picked).
    @discardableResult
    func applyNow(_ profile: Profile, remember: Bool = true) -> Int {
        profileGeneration += 1
        applyingProfile += 1
        userDefaults.set(true, forKey: Self.applyPendingKey)
        // A check still reading put.io for the profile before would write its positions into this one.
        positionsCheck?.cancel()
        positionsCheck = nil
        lastPositionsCheck = nil
        library.adoptWatchState(watchState(for: profile), followsShared: profile.isMain)
        library.noteOtherDevices(profile.watch.log)
        var newSettings = settings
        newSettings.personal = profile.settings
        // Saved without a rebuild: personal settings are read where they're used, and a rebuild here would loop.
        if newSettings != settings {
            settings = newSettings
            newSettings.save(to: userDefaults)
        }
        let linkBefore = imdbLink
        appliedProfileID = profile.id
        appliedIsMain = profile.isMain
        recordApplied()
        // Its own log of recent plays before anything plays. Without the put.io account yet, plays wait in the log
        // and go to this profile's item once `syncWatchLog` knows it.
        let account = watchLogBase.map { profileWatchLogAccount(base: $0) }
        if watchLog.account != account {
            watchLog.use(account: nil)
            if let account { watchLog.use(account: account) }
        }
        if remember { profiles.setActive(profile.id) }
        lastSavedProfile = profile
        profileBaseline = ProfileBaseline(profile)
        configureIMDb()
        if imdbLink != linkBefore, imdbLink != nil { Task { await imdbWatchlist.load(force: true) } }
        return profileGeneration
    }

    /// The rest: lists in the local store, My List's item, alerts, the watch log; the main profile reads put.io's
    /// and the servers' positions again (`refreshContinueWatching` ignoring its interval).
    func finishApplying(_ profile: Profile, generation: Int) async {
        defer { applyingProfile -= 1 }
        await myList.use(account: Self.myListAccount(profileID: profile.id, isMain: profile.isMain), changes: profile.myList)
        guard generation == profileGeneration else { return }
        await store.update { state in
            state.followedShows = MyListLog.titles(profile.followed)
            state.recentSearches = profile.recentSearches
            state.subtitleChoices = profile.subtitleChoices
        }
        guard generation == profileGeneration else { return }
        await episodeAlerts.load()
        guard generation == profileGeneration else { return }
        await syncWatchLog()
        // The saved library's positions are this profile's too; then nothing is half done.
        await library.saveWatchState()
        guard generation == profileGeneration else { return }
        userDefaults.removeObject(forKey: Self.applyPendingKey)
        guard profile.isMain, let check = continueWatchingCheck(minInterval: 0, now: Date()) else { return }
        // Not waited for (put.io can be slow); a `refreshContinueWatching` meanwhile waits for this one.
        Task {
            await check.value
            if positionsCheck == check { positionsCheck = nil }
        }
    }

    /// The profile's watch state; for the one the app already holds, what's here and as new stays as it is (a
    /// position put.io wasn't sent yet keeps waiting to be sent).
    func watchState(for profile: Profile) -> ProfileWatchState {
        var state = profile.watch
        // The main profile is what the app held before any profile (first start, a device joining).
        let held = appliedProfileID == profile.id || (appliedProfileID == nil && appliedIsMain && profile.isMain)
        guard held else { return state }
        let here = library.exportWatchState()
        // The profile's dates are to the millisecond; a position from here rounds to within half of one.
        for (id, mine) in here.positions where (state.positions[id]?.at ?? .distantPast) <= mine.at.addingTimeInterval(0.001) {
            state.positions[id] = mine
        }
        state.hiddenCards.merge(here.hiddenCards) { _, mine in mine }
        return state
    }

    /// The watch log's Keychain account: put.io's (`base`) for the main profile, its own for another, so another
    /// profile's plays never land in the main profile's log.
    func profileWatchLogAccount(base: String) -> String {
        guard !appliedIsMain, let id = appliedProfileID else { return base }
        return "\(base).\(id)"
    }

    static func myListAccount(profileID: String, isMain: Bool) -> String {
        isMain ? MyListLog.account : "\(MyListLog.account).\(profileID)"
    }

    /// The profile the app held when it was last open, of whichever account.
    static func appliedRecord(in defaults: UserDefaults) -> (account: String, id: String, isMain: Bool)? {
        guard let record = defaults.dictionary(forKey: appliedRecordKey), let account = record["account"] as? String,
              let id = record["id"] as? String else { return nil }
        return (account, id, record["isMain"] as? Bool ?? true)
    }

    /// Keeps which profile the app holds, for the next launch.
    func recordApplied() {
        guard let account = profilesAccountKey, let id = appliedProfileID else {
            userDefaults.removeObject(forKey: Self.appliedRecordKey)
            return
        }
        userDefaults.set(["account": account, "id": id, "isMain": appliedIsMain], forKey: Self.appliedRecordKey)
    }

    /// The account a put.io token's profiles are kept under: put.io's account once it was learned with that token,
    /// else one made from the token (the account itself takes a request, and the app starts offline too).
    static func profilesAccountKey(token: String, defaults: UserDefaults) -> String {
        defaults.string(forKey: "\(accountForTokenKey).\(tokenHash(token))") ?? "putio-\(tokenHash(token))"
    }

    /// Another profile's IMDb link changed: kept and saved with it (the synced token is the main profile's).
    func saveProfileLink(_ profile: Profile) async {
        profiles.keep(profile)
        configureIMDb()
        let account = profilesAccountGeneration
        if await profiles.save(profile), account == profilesAccountGeneration, appliedProfileID == profile.id,
           let saved = profiles.all.first(where: { $0.id == profile.id }) {
            // The app's other changes since the last save aren't in this copy: the next check still saves them.
            lastSavedProfile = saved
        }
    }

    // MARK: - Start, put.io changes

    private func startProfilesOnce(now: Date) async {
        let account = profilesAccountGeneration
        guard let putio, profiles.isEnabled else { return }
        // A reset (launch, sign-out) finishes first: what it clears isn't captured into a profile.
        await profileReset?.value
        // After the library's saved copy: its positions are the applied profile's, and go into it below.
        await library.loadCached()
        let info = try? await putio.accountInfo()
        guard account == profilesAccountGeneration else { return }
        if let info {
            if watchLogBase == nil { watchLogBase = WatchLog.account(for: info) }
            learnProfilesAccount(WatchLog.account(for: info))
        }
        // Before put.io is read: the local copy is what the app last saved, so only what changed since counts as
        // this device's change.
        if let id = appliedProfileID, profileBaseline?.id != id, let local = profiles.all.first(where: { $0.id == id }) {
            profileBaseline = ProfileBaseline(local)
        }
        let read = await profiles.refresh(now: now)
        guard account == profilesAccountGeneration else { return }

        if profiles.all.isEmpty {
            // Unread: put.io may have a main profile already, so none is made blind; the next start tries again.
            guard read else { return }
            // The first time: everything the app has becomes the main profile's.
            let main = Profile(name: info?.username ?? "Me", icon: .popcorn, isMain: true, settings: settings.personal, now: now)
            guard let first = await capture(into: main, baseline: nil, now: now)?.profile,
                  account == profilesAccountGeneration else { return }
            await profiles.add(first)
        } else if let id = appliedProfileID, let local = profiles.all.first(where: { $0.id == id }) {
            // What changed here since its last save (the app may have quit first) goes into its profile.
            if let captured = await capture(into: local, baseline: profileBaseline, now: now)?.profile,
               account == profilesAccountGeneration, !captured.sameContent(as: local) {
                await profiles.save(captured, now: now)
            }
        } else if appliedProfileID == nil, let main = profiles.all.first(where: \.isMain) {
            // A device that never had profiles joins: its positions and lists go into the main profile, whose
            // settings and searches stay as they are.
            let joining = ProfileBaseline(id: main.id, followed: [], settings: nil, recentSearches: nil)
            if let captured = await capture(into: main, baseline: joining, now: now)?.profile,
               account == profilesAccountGeneration, !captured.sameContent(as: main) {
                await profiles.save(captured, now: now)
            }
        }
        // (A profile applied here that's gone from put.io: what the app holds of it is replaced below.)
        guard account == profilesAccountGeneration, !profiles.all.isEmpty else { return }

        let remembered = profiles.rememberedID
        #if os(tvOS)
        // Apple TV asks who's watching at every launch.
        let asks = profiles.all.count > 1
        #else
        let asks = false
        #endif
        profilePicked = profiles.all.count <= 1 || (!asks && remembered != nil)
        if !asks, let id = remembered ?? profiles.all.first(where: \.isMain)?.id ?? profiles.all.first?.id,
           let pick = profiles.all.first(where: { $0.id == id }) {
            // Positions this device played as the main profile that put.io wasn't sent yet: sent first.
            if pick.isMain, appliedIsMain { await library.sendPending() }
            await apply(pick)
        }
        guard account == profilesAccountGeneration else { return }
        profilesStarted = true
        startProfileSaveLoop()
    }

    private func startProfileSaveLoop() {
        profileSaveLoop?.cancel()
        profileSaveLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { return }
                await self.saveActiveProfileIfChanged()
            }
        }
    }

    /// put.io is going away (signed out, or another account), before the library drops its files: the applied
    /// profile's last changes go into its local copy (sent by the next refresh after signing in to that account again),
    /// and the app is one person again, the main profile, without put.io's watch state (that account's).
    func leaveProfiles(now: Date = Date()) {
        guard profiles.isEnabled else { return }
        profilesAccountGeneration += 1
        // That account's log of recent plays isn't the next one's.
        watchLogBase = nil
        if let id = appliedProfileID, applyingProfile == 0, let local = profiles.all.first(where: { $0.id == id }) {
            let captured = captureNow(into: local, baseline: profileBaseline, now: now,
                                      followed: episodeAlerts.hasLoaded ? episodeAlerts.followed : nil,
                                      searches: nil, subtitleChoices: nil).profile
            if !captured.sameContent(as: local) { profiles.keep(captured) }
        }
        if !appliedIsMain { resetToMainOrDefaults(profiles.all.first(where: \.isMain), withoutPutio: true) }
    }

    /// The app as one person: the main profile's copy when there is one, else the defaults (empty lists and
    /// positions, default personal settings). Everything a profile holds is replaced, nothing piecemeal.
    func resetToMainOrDefaults(_ main: Profile?, withoutPutio: Bool) {
        var profile = main ?? Profile(id: "", name: "", icon: .popcorn, isMain: true, settings: AppSettings.defaults.personal,
                                      now: .distantPast)
        if withoutPutio {
            profile.subtitleChoices = profile.subtitleChoices.filter { !SourceID.isPutio($0.key) }
            profile.watch.positions = profile.watch.positions.filter { !SourceID.isPutio($0.key) }
            profile.watch.hiddenCards = profile.watch.hiddenCards.filter { !SourceID.isPutio($0.key) }
            profile.watch.log = profile.watch.log.filter { !SourceID.isPutio($0.fileID) }
        }
        // The saved library's positions are the old profile's: never read back as these.
        library.ignoreCachedWatchState()
        let generation = applyNow(profile, remember: false)
        if main == nil {
            appliedProfileID = nil
            recordApplied()
            lastSavedProfile = nil
            profileBaseline = nil
        }
        profileReset = Task { await finishApplying(profile, generation: generation) }
    }

    /// At launch: the app's state may be a profile's it can't be holding (another account's, or signed out while it
    /// was another profile, e.g. the token not restored from a backup), or an apply the app quit in the middle of.
    /// Then it starts as one person with the defaults, before anything can capture that state into a profile.
    func resetStaleProfileAtLaunch(record: (account: String, id: String, isMain: Bool)?, account: String?) {
        let stale = record.map { !$0.isMain && $0.account != account } ?? false
        guard stale || userDefaults.bool(forKey: Self.applyPendingKey) else { return }
        resetToMainOrDefaults(nil, withoutPutio: true)
    }

    /// put.io was connected, disconnected or changed account (from `rebuild`, only then; `leaveProfiles` ran first).
    func configureProfiles(accountChanged: Bool) {
        profilesAccountGeneration += 1
        profilesStart = nil
        profileSaveLoop?.cancel()
        profileSaveLoop = nil
        profilesStarted = false
        profilePicked = false
        watchLogBase = nil
        profilesAccountKey = tokens.read(.putio).map { Self.profilesAccountKey(token: $0, defaults: userDefaults) }
        profiles.configure(store: putio.map { ProfileStore(putio: $0) }, account: profilesAccountKey)
        if accountChanged {
            // What the app holds (the main profile, after `leaveProfiles`) is this account's only if it was its.
            appliedProfileID = Self.appliedRecord(in: userDefaults).flatMap { record in
                record.account == profilesAccountKey && record.isMain == appliedIsMain ? record.id : nil
            }
        }
    }

    /// put.io said which account this is: the local copies, the remembered pick and what the app holds move to it
    /// from the key used until now. The token remembers it, so the next launch uses it before asking.
    func learnProfilesAccount(_ learned: String) {
        guard let token = tokens.read(.putio) else { return }
        userDefaults.set(learned, forKey: "\(Self.accountForTokenKey).\(Self.tokenHash(token))")
        let old = profilesAccountKey
        guard learned != old else { return }
        profiles.adopt(account: learned)
        profilesAccountKey = learned
        let record = Self.appliedRecord(in: userDefaults)
        if let record, record.account == old {
            recordApplied()
        } else if appliedProfileID == nil, let record, record.account == learned, record.isMain == appliedIsMain {
            // Signed in again to the account the app held a profile of (with a new token).
            appliedProfileID = record.id
        }
    }

    /// A put.io token as a key (never the token itself).
    static func tokenHash(_ token: String) -> String {
        // FNV-1a: the same on every launch (Swift's `hashValue` isn't).
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in token.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }
}
