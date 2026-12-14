import AMDBCore
import Foundation

// Profiles in the app: the state, in brief (properties on `AppModel` unless noted).
//
// Which profile the app holds
// - `appliedProfileID` / `appliedIsMain`: whose watch state, lists and settings the app holds (kept across launches,
//   `appliedRecordKey`); nil: none yet, the app's own data. `appliedIsMain` decides whether put.io's and the servers'
//   watch state are read and sent (`LibraryIndex.followsSharedWatchState`).
// - `profiles.activeID`: the profile picked (remembered per account on iPhone, iPad and Mac).
// - `profilePicked`: someone picked on this device (this launch on Apple TV); false: Who's watching? asks.
// - `hasUnclaimedHistory`: a joining device's own data, nobody's until the first pick (out of put.io meanwhile);
//   `historyClaimed`: it was given this session, so a start still running doesn't hold it again.
//
// Guards for work that spans an `await`
// - `profileGeneration`: bumped by every apply; a capture or apply step that spanned one gives up.
// - `applyingProfile`: applies under way; nothing is captured meanwhile (the app is half one profile, half another).
// - `profilesAccountGeneration`: bumped when put.io connects, disconnects or changes account; profile work for the
//   old account stops.
// - `profilesStart` / `profilesStarted`: the start (first read of put.io) under way / done; `profileReset`: a reset
//   to one person whose lists aren't in place yet; `applyPendingKey`: an apply the app quit in the middle of.
//
// Saving
// - `profileSaveLoop`: the 30-second check (`saveActiveProfileIfChanged`). `lastProfileMark`: what could change the
//   profile at the last check (nothing new: nothing captured). `lastProfileSaveAt`: at most one save a minute while
//   something plays. `lastSavedProfile`: the copy last saved (a capture equal to it isn't uploaded).
//   `profileBaseline`: what the app showed at the last capture (tells this device's changes from other devices').
// - `lastProfilesRefresh`: put.io's profiles last read after the start (`refreshProfiles`, at most once a minute
//   unless Who's watching? opens).
// - `mainUnsentKey` (UserDefaults, per account): the main profile's positions put.io wasn't sent yet while another
//   profile is the app's; `mainUnsentSend` sends them. `givenHistoryKey`: what this device gave another profile.

/// What the app holds of the person at a capture (`AppModel.captured`): copies, so the work runs off the main actor.
struct CapturedState: Sendable {
    var watch: ProfileWatchState
    var log: [WatchLogEntry]
    var personal: PersonalSettings
    var myList: [MyListChange]
    var followed: [SavedTitle]?
    var searches: [String]?
    var subtitleChoices: [Int64: SubtitleChoice]?
    /// The profile's ratings (`AppModel.ratings`).
    var ratings: [String: TitleRating] = [:]
    /// Files gone from the library long enough (`LibraryIndex.longGone`): their positions and removed cards leave the
    /// profile (a position put.io wasn't sent yet stays).
    var longGone: Set<Int64> = []
}

/// What the app showed when its state last went into the applied profile's local copy. A capture compares with it to
/// tell what changed here (a show followed, a setting) from what another device changed in the profile meanwhile, so
/// this device's older view never undoes a newer change made elsewhere.
struct ProfileBaseline: Sendable {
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
    /// Set while this device's history waits for its first pick (`hasUnclaimedHistory`), so a relaunch keeps it aside.
    static let unclaimedHistoryKey = "amdb.profile.unclaimedHistory"
    /// Per account (`.<account>`): what this device gave another profile (`GivenHistory`).
    static let givenHistoryKey = "amdb.profile.givenHistory"
    /// Per account (`.<account>`): the main profile's positions put.io wasn't sent yet, while another profile is the
    /// app's (`mainUnsent`).
    static let mainUnsentKey = "amdb.profile.mainUnsent"

    /// The profile last used on this device when it's a Kids profile: Apple TV opens straight into it instead of
    /// asking Who's watching? (leaving it needs the PIN).
    var rememberedKidsID: String? {
        guard let id = profiles.rememberedID, profiles.all.first(where: { $0.id == id })?.isKids == true else { return nil }
        return id
    }

    /// The built-in Guest is the app's profile: it records and syncs nothing (no watch log, saved positions, marks,
    /// ratings, My List, followed shows, recent searches or subtitle picks; nothing to put.io, the servers, IMDb or a
    /// profile file). Positions stay in memory for the session, so Resume works. My List, rating and Mark watched
    /// buttons hide for it.
    public var isGuest: Bool {
        // `appliedProfileID` isn't observed: `activeID` is read first so a view showing this updates on a switch
        // (it changes with every pick, Guest's too).
        _ = profiles.activeID
        return profiles.isEnabled && appliedProfileID == Profile.guestID
    }

    /// Add Profile and Manage Profiles show once the profile list is here: put.io's was read, or this device has
    /// copies of it. Before that, on an account whose profiles aren't in put.io yet (the first device, offline), a
    /// profile added would be kept as an ordinary one and the main profile never made.
    public var canManageProfiles: Bool { profilesStarted || !profiles.all.isEmpty }

    /// "Continue as Guest" on "Couldn't load your profiles.": the app opens as Guest, from nothing of anyone's; a start
    /// that reads put.io later keeps the pick.
    public func continueAsGuest() async {
        await pickProfile(Profile.guestID, wait: .zero)
    }

    /// "Who's watching?" should show: on Apple TV until a profile is picked this launch (it opens straight into a Kids profile used last); on iPhone, iPad and Mac until
    /// one was ever picked on this device. Also with one profile (Guest is always a second choice; the demo without
    /// `-demoProfiles` alone opens straight in, `asksWithOneProfile`), and when the active profile went away. Before
    /// put.io's profiles are read, this device's copies tell.
    public var needsPicker: Bool {
        guard profiles.isEnabled, !profiles.all.isEmpty, profiles.all.count > 1 || asksWithOneProfile else { return false }
        guard profilesStarted else {
            return !profilePicked && ((asksWhoIsWatchingEveryLaunch && rememberedKidsID == nil) || profiles.rememberedID == nil)
        }
        return !profilePicked || profiles.activeID == nil
    }

    /// "Getting your profiles…" (or "Couldn't load your profiles.", `profileLoading`) is up instead of Home: put.io is
    /// connected, its profiles aren't read yet, and nobody's profile is remembered on this device (Apple TV never
    /// remembers one, but for a Kids profile used last, which it opens straight into). Then Who's watching? asks.
    public var showsProfilesLoading: Bool {
        guard profiles.isEnabled, !profilesStarted, !profilePicked else { return false }
        return (asksWhoIsWatchingEveryLaunch && rememberedKidsID == nil) || profiles.rememberedID == nil
    }

    /// "Try Again" after the profiles couldn't be read.
    public func retryProfiles() async {
        await startProfiles()
    }

    /// The IMDb watchlist link in use: the active profile's for a profile other than the main one, else the token.
    /// A Kids profile has none: no IMDb history or watchlist sync.
    public var imdbLink: String? {
        guard activeKids == nil, !isGuest else { return nil }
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
        await apply(profile, remember: true)
    }

    /// `remember: false`: in use, but not picked (Who's watching? asks again at the next launch).
    func apply(_ profile: Profile, remember: Bool) async {
        let generation = applyNow(profile, remember: remember)
        await finishApplying(profile, generation: generation)
    }

    /// Captures the active profile, then applies `id`'s and remembers it. Callers must not switch while a player is
    /// open: its positions would land in the next profile.
    public func switchProfile(to id: String, now: Date = Date()) async {
        guard profiles.profile(id: id) != nil else { return }
        // This device's history nobody took goes into the main profile, as before profiles, so nothing is lost. Kept
        // here at once, uploaded after the switch.
        var claimed: Profile?
        if hasUnclaimedHistory, let main = profiles.all.first(where: \.isMain) {
            // (Not claimed: a profile was being applied meanwhile. The history stays, and so does the picker.)
            guard let kept = await claimHistoryNow(for: main.id, now: now) else { return }
            claimed = kept
        }
        profilePicked = true
        // Kept here at once; uploaded after the switch, so the next profile doesn't wait for put.io.
        let previous = await keepActiveProfileIfChanged(now: now)
        guard let target = profiles.profile(id: id) else { return }
        await apply(target)
        // The main profile's positions put.io wasn't sent yet (kept by `applyNow`): sent without waiting. (Staying
        // with main, they stay pending in the library and are sent from there.)
        if !target.isMain { mainUnsentSend = Task { await sendMainUnsent() } }
        // Not recorded as the applied profile's save: that's the new profile now.
        if let previous { Task { await profiles.save(previous) } }
        if let claimed, claimed.id != previous?.id { Task { await profiles.save(claimed) } }
    }

    /// A profile picked on Who's watching?. A start still reading put.io is waited for only `wait` at most: then the
    /// switch goes ahead from this device's copies, and that start, when it finishes, keeps the pick.
    public func pickProfile(_ id: String, wait: Duration = .seconds(3)) async {
        guard profiles.profile(id: id) != nil else { return }
        let wasPicked = profilePicked
        // Before waiting: a start under way doesn't ask again or apply another profile when it finishes.
        profilePicked = true
        // Joins the start under way, or starts one when the last couldn't (nothing once started).
        let start = Task { await self.startProfiles() }
        await Self.wait(for: start, atMost: wait)
        await switchProfile(to: id)
        // Didn't happen (the profile went away meanwhile): Who's watching? asks again.
        if profiles.activeID != id || appliedProfileID != id { profilePicked = wasPicked }
    }

    /// Gives this device's history (`hasUnclaimedHistory`) to `profileID` and saves it: positions, plays, My List,
    /// followed shows, subtitle choices; a new profile also the settings, searches and IMDb link (the main profile
    /// keeps its own, as when a device joined before). Taken by the main profile, positions put.io wasn't sent yet
    /// are still sent; taken by another, they're its own and never go to put.io, and main stays as put.io has it.
    /// False when there was nothing to give, or it couldn't be taken now (the history stays unclaimed). Kept here
    /// when put.io can't be reached (sent with the next save).
    @discardableResult
    public func claimHistory(for profileID: String, now: Date = Date()) async -> Bool {
        guard let kept = await claimHistoryNow(for: profileID, now: now) else { return false }
        await profiles.save(kept, now: now)
        return true
    }

    /// The claim, kept in the local copy (nil: nothing to claim, or a profile was being applied meanwhile).
    func claimHistoryNow(for id: String, now: Date) async -> Profile? {
        guard hasUnclaimedHistory, let target = profiles.all.first(where: { $0.id == id }) else { return nil }
        let account = profilesAccountGeneration
        let baseline = target.isMain ? ProfileBaseline(id: id, followed: [], settings: nil, recentSearches: nil) : nil
        guard var captured = await capture(into: target, baseline: baseline, now: now)?.profile,
              account == profilesAccountGeneration, hasUnclaimedHistory else { return nil }
        // The link the app used was this device's (the main profile has its own, the synced token).
        if !target.isMain, captured.imdbLink == nil, let link = tokens.read(.imdb) {
            captured.imdbLink = link
            captured.imdbLinkAt = ProfileFile.rounded(now)
        }
        // A refresh during the capture may have merged another device's changes into the local copy: kept too.
        let latest = profiles.all.first { $0.id == id } ?? target
        let kept = latest == target ? captured : Profiles.asSaved(Profile.merged(latest, captured, now: now))
        profiles.keep(kept)
        releaseUnclaimedHistory()
        historyClaimed = true
        if !kept.isMain { keepGivenHistory() }
        if kept.isMain {
            // As before profiles: the positions put.io wasn't sent yet are sent.
            library.holdSharedWatchState(false)
        } else {
            // The positions here are that profile's now: never sent to put.io, and not the main profile's to hold if
            // it's applied first. Until that profile is applied, a launch starts clean (its copy has them).
            appliedIsMain = false
            userDefaults.set(true, forKey: Self.applyPendingKey)
        }
        if profilesStarted, profileSaveLoop == nil { startProfileSaveLoop() }
        return kept
    }

    /// Deletes a profile from put.io, then here. When the app holds it, the main profile takes over: switched to once
    /// someone picked (it was in use), else only applied, and Who's watching? goes on asking. False when put.io
    /// couldn't be reached (the profile stays). Deleting a Kids profile clears the PIN, unless `resetsKidsPin` is
    /// false: the editor just set a new one for the Kids profiles left (`deletingNeedsNewKidsPin`).
    @discardableResult
    public func deleteProfile(_ id: String, resetsKidsPin: Bool = true, now: Date = Date()) async -> Bool {
        // The built-in Guest can't be deleted.
        guard id != Profile.guestID else { return false }
        let held = appliedProfileID == id || profiles.activeID == id
        let wasKids = profiles.all.first(where: { $0.id == id })?.isKids == true
        await profiles.delete(id)
        guard !profiles.all.contains(where: { $0.id == id }) else { return false }
        if wasKids, resetsKidsPin { await clearKidsPin(now: now) }
        guard held, let main = profiles.all.first(where: \.isMain) else { return true }
        if profilePicked { await switchProfile(to: main.id) } else { await apply(main, remember: false) }
        return true
    }

    /// The demo (`-demoUnclaimedHistory`): as on a device that joined an account with profiles, so Add Profile offers
    /// the history switch. Nothing is held back or kept for the next launch.
    public func showsUnclaimedHistoryForDemo() {
        hasUnclaimedHistory = true
    }

    /// This device's history waits for the first pick: kept aside (also across launches), out of put.io meanwhile.
    func holdUnclaimedHistory() {
        hasUnclaimedHistory = true
        userDefaults.set(true, forKey: Self.unclaimedHistoryKey)
        library.holdSharedWatchState(true)
    }

    func releaseUnclaimedHistory() {
        hasUnclaimedHistory = false
        userDefaults.removeObject(forKey: Self.unclaimedHistoryKey)
    }

    // MARK: - History given to another profile

    /// The pre-profile My List and plays live in iCloud Keychain items that are the main profile's (`mylist`,
    /// `watchlog.<account>`), shared with the user's other devices, so they're never edited. What this device gave
    /// another profile is remembered here instead, and hidden while the main profile is the app's, unless main's own
    /// file has it; so it never comes back to main on this device, nor goes into main's file from here.
    struct GivenHistory: Codable {
        /// My List changes by title id, up to the date given.
        var myList: [String: Date] = [:]
        var log: Set<WatchLogKey> = []
    }

    func givenHistory(account: String?) -> GivenHistory? {
        guard let account, let data = userDefaults.data(forKey: "\(Self.givenHistoryKey).\(account)") else { return nil }
        return try? JSONDecoder().decode(GivenHistory.self, from: data)
    }

    /// Adds what the app has now (the history just given) to the record.
    private func keepGivenHistory() {
        guard let account = profilesAccountKey else { return }
        var given = givenHistory(account: account) ?? GivenHistory()
        for change in myList.changes() {
            given.myList[change.title.id] = max(given.myList[change.title.id] ?? .distantPast, change.at)
        }
        given.log.formUnion(watchLog.entries.map(WatchLogKey.init))
        guard let data = try? JSONEncoder().encode(given) else { return }
        userDefaults.set(data, forKey: "\(Self.givenHistoryKey).\(account)")
    }

    /// While the main profile is the app's (`showingMain`), the history given away is hidden, except what `main`'s
    /// own file has; another profile's own items hide nothing.
    func hideGivenHistory(showingMain: Bool, main: Profile?) {
        guard showingMain, let given = givenHistory(account: profilesAccountKey) else {
            watchLog.hide([])
            myList.hide([:])
            return
        }
        let ownLog = Set((main?.watch.log ?? []).map(WatchLogKey.init))
        var ownList: [String: Date] = [:]
        for change in main?.myList ?? [] { ownList[change.title.id] = max(ownList[change.title.id] ?? .distantPast, change.at) }
        watchLog.hide(given.log.subtracting(ownLog))
        myList.hide(given.myList.filter { id, at in (ownList[id] ?? .distantPast) < at })
    }

    /// Watch state or lists of this device's own, worth giving to a profile: positions played here or on the user's
    /// other devices (put.io's alone are the main profile's anyway), recent plays, My List, followed shows.
    func deviceHasHistory() async -> Bool {
        let snapshot = await store.snapshot
        return library.exportWatchState().positions.values.contains { $0.source != .putio } || !watchLog.entries.isEmpty
            || !myList.items.isEmpty || !snapshot.myList.isEmpty || !snapshot.followedShows.isEmpty
    }

    // MARK: - Auto-clean

    /// Files someone on this device started and hasn't finished (at least `Watched.rewatchSeconds` in): the app's
    /// profile as the library has it now, and every other profile's copy here. Auto-clean never deletes these.
    public func autoCleanInProgress() -> Set<Int64> {
        func midway(_ position: WatchProgress) -> Bool { position.seconds >= Watched.rewatchSeconds && !position.isWatched }
        var ids = Set<Int64>()
        // Auto-clean ignores the built-in Guest: its plays (in memory only) neither finish nor hold back a file.
        if !isGuest {
            ids.formUnion(library.exportWatchState().positions.filter { midway($0.value) }.keys)
            for entry in library.entries where library.resumeSeconds(for: entry) >= Watched.rewatchSeconds && !library.isWatched(entry) {
                ids.insert(entry.id)
            }
        }
        // Main's progress as put.io knows it (its start-from), whichever profile is the app's: main's file doesn't keep
        // put.io's positions, and another profile doesn't read them.
        for entry in library.entries where entry.isPutio && entry.startFrom >= Watched.rewatchSeconds
            && !(appliedIsMain && library.isWatched(entry)) {
            ids.insert(entry.id)
        }
        // The app's profile: the library above is newer than its copy.
        for profile in profiles.all where profile.id != appliedProfileID {
            ids.formUnion(profile.watch.positions.filter { midway($0.value) }.keys)
        }
        return ids
    }

    /// Auto-clean's candidates now (`AutoCleaner.candidates`), sparing what anyone here is part-way through.
    public func autoCleanCandidates(olderThanDays: Int?, putioOnly: Bool = false, now: Date = Date()) async -> [LibraryEntry] {
        // A Kids profile never deletes put.io files, not even by the schedule a parent set.
        guard !isKidsActive else { return [] }
        let entries = putioOnly ? library.entries.filter(\.isPutio) : library.entries
        return AutoCleaner.candidates(entries: entries, finished: await store.snapshot.finished, olderThanDays: olderThanDays,
                                      now: now, inProgress: autoCleanInProgress())
    }

    /// `work`'s value, or nil once `limit` has passed since `watch` last moved (the work goes on).
    static func value<T: Sendable>(watching watch: LoadWatch, limit: Duration,
                                   _ work: @escaping @MainActor () async -> T) async -> T? {
        let box = ValueBox<T>()
        let task = Task { @MainActor in
            box.value = await work()
            box.done = true
        }
        while !box.done {
            let left = watch.last + limit - .now
            guard left > .zero else { return nil }
            await wait(for: task, atMost: left)
        }
        return box.value
    }

    /// Waits for `task`, or `limit` at most (the task goes on). The wait on `task` itself can't be cancelled (a
    /// task's value never is): it lingers until the task ends, then does nothing.
    static func wait(for task: Task<Void, Never>, atMost limit: Duration) async {
        let gate = WaitGate()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            gate.continuation = continuation
            gate.tasks = [
                Task { @MainActor in await task.value; gate.open() },
                Task { @MainActor in try? await Task.sleep(for: limit); gate.open() },
            ]
        }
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
        let account = profilesAccountGeneration
        profileLoadingSteps = ProfileLoadingSteps()
        profileLoading = .loading(progress: 0)
        let task = Task { await self.startProfilesOnce(now: now) }
        profilesStart = task
        await task.value
        if profilesStart == task { profilesStart = nil }
        // Not started (put.io couldn't be read, and this device has no copies to show): said, never Home as nobody.
        // (Another account meanwhile starts afresh.)
        if account == profilesAccountGeneration, !profilesStarted { profileLoading = .failed }
    }

    /// The start under way got a step further (not once put.io changed account).
    private func noteProfileLoading(account: Int, _ step: (inout ProfileLoadingSteps) -> Void) {
        guard account == profilesAccountGeneration, case .loading = profileLoading else { return }
        step(&profileLoadingSteps)
        profileLoading = .loading(progress: profileLoadingSteps.progress)
    }

    /// How often the profile is saved at most while something plays (the player saves its position every few seconds).
    static let playbackSaveInterval: TimeInterval = 60

    /// How often coming back to the app reads put.io's profiles at most (Who's watching? reads them whenever it opens).
    static let profilesRefreshInterval: TimeInterval = 60

    /// Reads put.io's profiles again once they've started (coming back to the app; `force`: Who's watching? opening),
    /// and puts in place what changed elsewhere in the app's profile (`adoptChangesFromElsewhere`). A profile deleted
    /// elsewhere is left (`fallBackFromDeletedProfile`).
    public func refreshProfiles(force: Bool = false, now: Date = Date()) async {
        guard profilesStarted, profilesStart == nil, profiles.isEnabled else { return }
        if !force, let last = lastProfilesRefresh, now.timeIntervalSince(last) < Self.profilesRefreshInterval { return }
        lastProfilesRefresh = now
        // settings.json too (another device may have changed the OpenSubtitles account).
        readAccountSettings()
        let account = profilesAccountGeneration
        // This device's changes go into its copy first: what the read brings on top is what changed elsewhere.
        _ = await keepActiveProfileIfChanged(now: now)
        guard account == profilesAccountGeneration else { return }
        let id = appliedProfileID
        let before = id.flatMap { id in profiles.all.first { $0.id == id } }
        let generation = profileGeneration
        guard await profiles.refresh(now: now), account == profilesAccountGeneration else { return }
        await followDemotedMain(now: now)
        await fallBackFromDeletedProfile(now: now)
        guard generation == profileGeneration, applyingProfile == 0, let id, appliedProfileID == id, let before,
              let after = profiles.all.first(where: { $0.id == id }), after != before else { return }
        await adoptChangesFromElsewhere(before: before, after: after)
    }

    /// The app's profile changed elsewhere (`before` → `after`, its copy before and after a read of put.io): its name
    /// and picture show from the copy; settings, the IMDb link and lists are the copy's now (a list changed here
    /// meanwhile stays); positions merge, newest wins, so a video playing here keeps its own. The next save carries
    /// the merged copy.
    func adoptChangesFromElsewhere(before: Profile, after: Profile) async {
        let generation = profileGeneration
        if after.settings != before.settings {
            var newSettings = settings
            newSettings.personal = after.settings
            // Saved without a rebuild, as when a profile is applied.
            if newSettings != settings {
                settings = newSettings
                newSettings.save(to: userDefaults)
            }
        }
        let positions = after.watch.positions.filter { before.watch.positions[$0.key] != $0.value }
        let cards = after.watch.hiddenCards.filter { before.watch.hiddenCards[$0.key] != $0.value }
        let titles = after.watch.titles.filter { before.watch.titles[$0.key] != $0.value }
        library.noteProfileCopy(positions: positions, hiddenCards: cards, titles: titles)
        // Ratings merge, newest wins: one made here meanwhile stays.
        if after.ratings != before.ratings {
            let merged = TitleRatings.merged(ratings, after.ratings)
            if merged != ratings {
                ratings = merged
                ratingsChanged()
            }
        }
        if after.watch.log != before.watch.log { library.noteOtherDevices(after.watch.log) }
        if !after.isMain, after.imdbLink != before.imdbLink {
            configureIMDb()
            if imdbLink != nil { Task { await imdbWatchlist.load(force: true) } }
        }
        if after.myList != before.myList { await myList.use(account: myList.account, changes: after.myList) }
        guard generation == profileGeneration else { return }
        let followedBefore = MyListLog.titles(before.followed)
        let followedAfter = MyListLog.titles(after.followed)
        let searchesBefore = before.recentSearches
        let searchesAfter = after.recentSearches
        let choices = after.subtitleChoices.filter { before.subtitleChoices[$0.key] != $0.value }
        await store.update { state in
            // Only lists this device didn't change meanwhile: a change here is newer, and the next save sends it.
            if state.followedShows == followedBefore { state.followedShows = followedAfter }
            if state.recentSearches == searchesBefore { state.recentSearches = searchesAfter }
            state.subtitleChoices.merge(choices) { _, theirs in theirs }
        }
        guard generation == profileGeneration else { return }
        let followedNow = await store.snapshot.followedShows
        let followedChanged = followedAfter != followedBefore && followedNow == followedAfter
        guard generation == profileGeneration else { return }
        if followedChanged { await episodeAlerts.load() }
        guard generation == profileGeneration else { return }
        // What the app shows now is the copy's, but for a list changed here meanwhile (still a change of this device's).
        profileBaseline = ProfileBaseline(after)
        lastProfileMark = nil
    }

    /// Saves the active profile when it changed since the last save (the 30-second check, leaving, player closed).
    /// Nothing that can change it changed since the last check (`ProfileChangeMark`): nothing is captured.
    /// `throttled` (the 30-second check): while something plays, not more than once a minute.
    public func saveActiveProfileIfChanged(now: Date = Date(), throttled: Bool = false) async {
        // The built-in Guest has no file: nothing to save.
        guard profiles.isEnabled, let id = appliedProfileID, id != Profile.guestID else { return }
        // Deleted on another device (and not left yet: a video was playing): left now if nothing plays.
        guard profiles.all.contains(where: { $0.id == id }) else { return await fallBackFromDeletedProfile(now: now) }
        let account = profilesAccountGeneration
        let mark = await profileChangeMark(id: id)
        guard account == profilesAccountGeneration, appliedProfileID == id, mark != lastProfileMark else { return }
        if throttled, library.isPlayingNow(now: now), let last = lastProfileSaveAt,
           now.timeIntervalSince(last) < Self.playbackSaveInterval { return }
        guard let kept = await keepActiveProfileIfChanged(now: now) else {
            if account == profilesAccountGeneration, appliedProfileID == id { lastProfileMark = mark }
            return
        }
        lastProfileSaveAt = now
        let sent = await profiles.save(kept, now: now)
        // Not sent (put.io unreachable): the next check tries again.
        if sent, account == profilesAccountGeneration, appliedProfileID == kept.id {
            lastSavedProfile = profiles.all.first { $0.id == kept.id }
            lastProfileMark = mark
        }
        if account == profilesAccountGeneration { await fallBackFromDeletedProfile(now: now) }
    }

    /// The profile the app holds was deleted on another device (`Profiles` dropped it): the main profile takes over,
    /// switched to on iPhone, iPad and Mac; Apple TV asks Who's watching? again. Never while a video plays (its plays
    /// would become main's, and go to put.io and main's log): the next check after it stops does it (the player's
    /// close saves the profile).
    func fallBackFromDeletedProfile(now: Date = Date()) async {
        guard profilesStarted, applyingProfile == 0, !isPlaying(now: now), let id = appliedProfileID, id != Profile.guestID,
              !profiles.all.contains(where: { $0.id == id }), let main = profiles.all.first(where: \.isMain) else { return }
        if asksWhoIsWatchingEveryLaunch { profilePicked = false }
        await apply(main, remember: profilePicked && !asksWhoIsWatchingEveryLaunch)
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

    // MARK: - The main profile's unsent positions

    /// The main profile's positions put.io wasn't sent yet, while another profile is the app's: the library holds that
    /// profile's then, and main's local copy keeps positions as put.io should have them, so they're kept here (per
    /// account, across launches) until put.io has them. Applying main makes them pending again (`watchState(for:)`).
    func mainUnsent() -> [Int64: WatchProgress] {
        guard let account = profilesAccountKey, let data = userDefaults.data(forKey: "\(Self.mainUnsentKey).\(account)"),
              let saved = try? JSONDecoder().decode([String: WatchProgress].self, from: data) else { return [:] }
        return Dictionary(saved.compactMap { key, value in Int64(key).map { ($0, value) } }) { first, _ in first }
    }

    func setMainUnsent(_ positions: [Int64: WatchProgress]) {
        guard let account = profilesAccountKey else { return }
        let key = "\(Self.mainUnsentKey).\(account)"
        guard !positions.isEmpty,
              let data = try? JSONEncoder().encode(Dictionary(uniqueKeysWithValues: positions.map { (String($0.key), $0.value) }))
        else { return userDefaults.removeObject(forKey: key) }
        userDefaults.set(data, forKey: key)
    }

    /// The main profile is leaving the library: what put.io wasn't sent yet is kept (`mainUnsent`).
    private func keepMainUnsent() {
        let pending = library.pendingPositions
        guard !pending.isEmpty else { return }
        let positions = library.exportWatchState().positions
        var kept = mainUnsent()
        for item in pending {
            guard let position = positions[item.fileID], position.at >= (kept[item.fileID]?.at ?? .distantPast) else { continue }
            kept[item.fileID] = position
        }
        setMainUnsent(kept)
    }

    /// Sends the main profile's kept positions (`mainUnsent`) while another profile is the app's; each one put.io
    /// takes (or no longer has the file of) is done. One that fails waits for the next check.
    func sendMainUnsent() async {
        guard let putio, !appliedIsMain else { return }
        for (id, position) in mainUnsent().sorted(by: { $0.value.at < $1.value.at }) {
            guard !Task.isCancelled, !appliedIsMain else { return }
            do {
                try await LibraryIndex.send(position.seconds, fileID: id, to: putio)
            } catch AppError.http(_, status: 404) {
            } catch {
                continue
            }
            var kept = mainUnsent()
            if kept[id]?.at == position.at { kept[id] = nil }
            setMainUnsent(kept)
        }
    }

    // MARK: - Capture

    /// The app's state merged into `profile`, and what the app showed (the next baseline). Nil when a profile was
    /// being applied meanwhile (the app's state was half one profile's, half another's). The merge and the file
    /// round trip run off the main actor (a profile can hold thousands of positions).
    func capture(into profile: Profile, baseline: ProfileBaseline?, now: Date) async -> (profile: Profile, seen: ProfileBaseline)? {
        guard applyingProfile == 0 else { return nil }
        let generation = profileGeneration
        let snapshot = await store.snapshot
        guard generation == profileGeneration, applyingProfile == 0 else { return nil }
        let state = captureState(followed: snapshot.followedShows, searches: snapshot.recentSearches,
                                 subtitleChoices: snapshot.subtitleChoices, now: now)
        let captured = await Task.detached(priority: .utility) {
            Self.captured(state, into: profile, baseline: baseline, now: now)
        }.value
        guard generation == profileGeneration, applyingProfile == 0 else { return nil }
        return captured
    }

    /// The capture at once, on the main actor (signing out), with the lists the local store holds passed in (nil: not
    /// known here, the profile's are kept).
    func captureNow(into profile: Profile, baseline: ProfileBaseline?, now: Date, followed: [SavedTitle]?,
                    searches: [String]?, subtitleChoices: [Int64: SubtitleChoice]?) -> (profile: Profile, seen: ProfileBaseline) {
        Self.captured(captureState(followed: followed, searches: searches, subtitleChoices: subtitleChoices, now: now),
                      into: profile, baseline: baseline, now: now)
    }

    /// What the app holds of the person now (cheap copies: the work is in `captured`).
    private func captureState(followed: [SavedTitle]?, searches: [String]?,
                              subtitleChoices: [Int64: SubtitleChoice]?, now: Date) -> CapturedState {
        profileCaptures += 1
        return CapturedState(watch: library.exportWatchState(), log: watchLog.entries, personal: settings.personal,
                             myList: myList.changes(), followed: followed, searches: searches, subtitleChoices: subtitleChoices,
                             ratings: ratings, longGone: library.longGone(now: now))
    }

    /// The app's state (`state`) merged into `profile`, as put.io will have it, and what the app showed.
    nonisolated static func captured(_ state: CapturedState, into profile: Profile, baseline: ProfileBaseline?,
                                     now: Date) -> (profile: Profile, seen: ProfileBaseline) {
        // To the millisecond, as the file has it: a capture with nothing new compares equal to the saved copy.
        let now = ProfileFile.rounded(now)
        let base = baseline?.id == profile.id ? baseline : nil
        var mine = profile
        mine.watch = state.watch
        // put.io is the main profile's source of truth for its positions: the ones read from it stay out of main's
        // file (each look at put.io would change it otherwise). Played here or on another device, they go in.
        if profile.isMain { mine.watch.positions = mine.watch.positions.filter { $0.value.source != .putio } }
        // Only what a position says counts; a newer date for the same thing (put.io confirming it) changes nothing.
        for (id, here) in mine.watch.positions {
            if let known = profile.watch.positions[id], known.sameProgress(as: here) { mine.watch.positions[id] = known }
        }
        mine.watch.log = state.log
        // Merged below with the profile's, newest wins (like `seen`).
        mine.ratings = state.ratings

        let personal = state.personal
        if personal != profile.settings, base == nil || base?.settings.map({ $0 != personal }) == true {
            mine.settings = personal
            // Settings a newer build wrote stay in the file.
            mine.settings.extra = profile.settings.extra
            mine.settingsAt = now
        }
        mine.myList = state.myList

        // Followed shows are a plain list here: what was followed or unfollowed since the baseline becomes dated
        // changes, so a show followed on another device meanwhile isn't removed for not being here.
        let before = base?.followed ?? MyListLog.titles(profile.followed)
        let followedHere = state.followed ?? before
        let hereIDs = Set(followedHere.map(\.id))
        let beforeIDs = Set(before.map(\.id))
        let follows = followedHere.filter { !beforeIDs.contains($0.id) }.map { MyListChange(title: $0, at: now, removed: false) }
        let unfollows = before.filter { !hereIDs.contains($0.id) }.map { MyListChange(title: $0, at: now, removed: true) }
        mine.followed = MyListLog.merged(profile.followed, follows + unfollows, now: now)

        let searches = state.searches
        let searchedHere = searches.map { searches in
            searches != profile.recentSearches && (base == nil || base?.recentSearches.map { $0 != searches } == true)
        } ?? false
        mine.recentSearches = searchedHere ? searches ?? [] : profile.recentSearches
        // Per file this device's pick wins (a pick changed elsewhere meanwhile is overwritten by an older one here).
        mine.subtitleChoices = profile.subtitleChoices.merging(state.subtitleChoices ?? [:]) { _, here in here }

        mine.updatedAt = profile.updatedAt
        var result = Profile.merged(profile, mine, now: now)
        // `merged` takes these from the newer copy; here the app's are the newer ones.
        result.recentSearches = mine.recentSearches
        result.subtitleChoices = mine.subtitleChoices
        // Files gone from here long ago: the profile stops carrying them (whichever copy still had them).
        if !state.longGone.isEmpty {
            result.watch.positions = result.watch.positions.filter { id, _ in
                !state.longGone.contains(id) || state.watch.positions[id]?.pending == true
            }
            result.watch.hiddenCards = result.watch.hiddenCards.filter { !state.longGone.contains($0.key) }
        }
        result = Profiles.asSaved(result)
        if !result.sameContent(as: profile) { result.updatedAt = max(now, profile.updatedAt) }
        let seen = ProfileBaseline(id: profile.id, followed: followedHere, settings: personal,
                                   recentSearches: searches ?? base?.recentSearches ?? profile.recentSearches)
        return (result, seen)
    }

    /// What can change the applied profile, cheaply compared: the 30-second check captures only when it differs
    /// from the last check's (a capture of thousands of positions isn't free).
    struct ProfileChangeMark: Equatable {
        var profileID: String
        var watchState: Int
        var log: Int
        var myList: Int
        var settings: PersonalSettings
        var followed: [SavedTitle]
        var searches: [String]
        var subtitleChoices: [Int64: SubtitleChoice]
        var ratings: Int
    }

    func profileChangeMark(id: String) async -> ProfileChangeMark {
        let snapshot = await store.snapshot
        return ProfileChangeMark(profileID: id, watchState: library.watchStateVersion, log: watchLog.version,
                                 myList: myList.version, settings: settings.personal, followed: snapshot.followedShows,
                                 searches: snapshot.recentSearches, subtitleChoices: snapshot.subtitleChoices,
                                 ratings: ratingsVersion)
    }

    // MARK: - Apply

    /// The part of applying that can't wait: watch state, settings, which Keychain items are used. Returns the
    /// generation `finishApplying` checks (another profile applied meanwhile wins).
    /// - Parameter remember: `false` leaves the remembered pick alone (falling back to the main profile at sign-out:
    ///   the next sign-in to that account goes back to the profile picked; applied at launch before anyone picked).
    @discardableResult
    /// - Parameter restoringUnsent: `false` (put.io going away) leaves the main profile's unsent positions out.
    func applyNow(_ profile: Profile, remember: Bool = true, restoringUnsent: Bool = true) -> Int {
        profileGeneration += 1
        applyingProfile += 1
        userDefaults.set(true, forKey: Self.applyPendingKey)
        // A check still reading put.io for the profile before would write its positions into this one.
        positionsCheck?.cancel()
        positionsCheck = nil
        lastPositionsCheck = nil
        // Leaving the main profile: its positions put.io wasn't sent yet are kept until it has them. Back to main: a
        // send of them still on its way stops (the library sends them now, and a newer one mustn't be overwritten).
        if appliedIsMain, !profile.isMain { keepMainUnsent() }
        if profile.isMain {
            mainUnsentSend?.cancel()
            mainUnsentSend = nil
        }
        // Guest's watch state stays in memory (never saved with the library).
        library.adoptWatchState(watchState(for: profile, restoringUnsent: restoringUnsent), followsShared: profile.isMain,
                                inMemoryOnly: profile.isGuest)
        // Its own ratings, never the profile's before (`ratings(for:)`), set once it's the applied one below.
        let newRatings = ratings(for: profile)
        library.noteOtherDevices(profile.watch.log)
        var newSettings = settings
        newSettings.personal = profile.settings
        // Saved without a rebuild: personal settings are read where they're used, and a rebuild here would loop.
        // (Guest's are the defaults, for this session: not saved.)
        if newSettings != settings {
            settings = newSettings
            if !profile.isGuest { newSettings.save(to: userDefaults) }
        }
        episodeAlerts.keepsNothing = profile.isGuest
        let linkBefore = imdbLink
        appliedProfileID = profile.id
        appliedIsMain = profile.isMain
        appliedIsKids = profile.isKids
        recordApplied()
        ratings = newRatings
        ratingsChanged()
        // Its own log of recent plays before anything plays. Without the put.io account yet, plays wait in the log
        // and go to this profile's item once `syncWatchLog` knows it.
        // Before its items are read: the history this device gave another profile isn't main's.
        hideGivenHistory(showingMain: profile.isMain, main: profile)
        let account = watchLogBase.map { profileWatchLogAccount(base: $0) }
        if watchLog.account != account {
            watchLog.use(account: nil)
            if let account { watchLog.use(account: account) }
        }
        profiles.setActive(profile.id, remember: remember)
        lastSavedProfile = profile
        lastProfileMark = nil
        profileBaseline = ProfileBaseline(profile)
        configureIMDb()
        if imdbLink != linkBefore, imdbLink != nil { Task { await imdbWatchlist.load(force: true) } }
        return profileGeneration
    }

    /// The rest: lists in the local store, My List's item, alerts, the watch log; the main profile reads put.io's
    /// and the servers' positions again (`refreshContinueWatching` ignoring its interval).
    func finishApplying(_ profile: Profile, generation: Int, restoringUnsent: Bool = true) async {
        defer { applyingProfile -= 1 }
        await myList.use(account: Self.myListAccount(profileID: profile.id, isMain: profile.isMain), changes: profile.myList,
                         keepsNothing: profile.isGuest)
        guard generation == profileGeneration else { return }
        await store.update { state in
            state.followedShows = MyListLog.titles(profile.followed)
            state.recentSearches = profile.recentSearches
            state.subtitleChoices = profile.subtitleChoices
        }
        guard generation == profileGeneration else { return }
        await episodeAlerts.load()
        guard generation == profileGeneration else { return }
        // put.io's account not known yet (put.io slow): looked up without holding up the switch. (Guest syncs nothing.)
        if !profile.isGuest {
            if watchLog.account == nil, watchLogBase == nil { Task { await syncWatchLog() } } else { await syncWatchLog() }
        }
        // The saved library's positions are this profile's too; then nothing is half done.
        await library.saveWatchState()
        guard generation == profileGeneration else { return }
        // The main profile's kept positions are pending in the library again (saved with it just now).
        if profile.isMain, restoringUnsent { setMainUnsent([:]) }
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
    func watchState(for profile: Profile, restoringUnsent: Bool = true) -> ProfileWatchState {
        var state = profile.watch
        // The main profile's positions put.io wasn't sent yet (`mainUnsent`) wait to be sent again, unless a newer one
        // came from elsewhere meanwhile.
        if profile.isMain, restoringUnsent {
            for (id, unsent) in mainUnsent() where (state.positions[id]?.at ?? .distantPast) <= unsent.at.addingTimeInterval(0.001) {
                var position = unsent
                position.pending = true
                position.source = .device
                position.watchedAt = WatchProgress.latest(unsent.watchedAt, state.positions[id]?.watchedAt)
                state.positions[id] = position
            }
        }
        guard holds(profile) else { return state }
        let here = library.exportWatchState()
        // The profile's dates are to the millisecond; a position from here rounds to within half of one.
        for (id, mine) in here.positions where (state.positions[id]?.at ?? .distantPast) <= mine.at.addingTimeInterval(0.001) {
            state.positions[id] = mine
        }
        state.hiddenCards.merge(here.hiddenCards) { _, mine in mine }
        state.titles.merge(here.titles) { theirs, mine in mine.at >= theirs.at ? mine : theirs }
        return state
    }

    /// Whether the app holds `profile` already (its state here is that profile's). The main profile is what the app
    /// held before any profile (first start, a device joining).
    func holds(_ profile: Profile) -> Bool {
        appliedProfileID == profile.id || (appliedProfileID == nil && appliedIsMain && profile.isMain)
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

    /// Whether the profile the app held when it was last open was a Kids profile ("isKids"; older records: no).
    static func appliedRecordIsKids(in defaults: UserDefaults) -> Bool {
        defaults.dictionary(forKey: appliedRecordKey)?["isKids"] as? Bool ?? false
    }

    /// Keeps which profile the app holds, for the next launch.
    func recordApplied() {
        guard let account = profilesAccountKey, let id = appliedProfileID else {
            userDefaults.removeObject(forKey: Self.appliedRecordKey)
            return
        }
        userDefaults.set(["account": account, "id": id, "isMain": appliedIsMain, "isKids": appliedIsKids],
                         forKey: Self.appliedRecordKey)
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
        // settings.json (the OpenSubtitles account) is read beside the profiles; the loading screen doesn't wait for it.
        readAccountSettings()
        // A reset (launch, sign-out) finishes first: what it clears isn't captured into a profile.
        await profileReset?.value
        // After the library's saved copy: its positions are the applied profile's, and go into it below.
        await library.loadCached()
        noteProfileLoading(account: account) { $0.library = true }
        // put.io gets `profilesLoadLimit` without a step forward (the account, the folder, each profile file): a slow
        // read that keeps moving (100 profiles on a slow connection) goes on, one that stalls (offline) stops there,
        // and the start goes on from this device's copies (or says it couldn't load them). What put.io answers later
        // still arrives.
        let watch = LoadWatch()
        let answered = await Self.value(watching: watch, limit: profilesLoadLimit) { try? await putio.accountInfo() }
        // An answer (even "can't") is a step; no answer within the limit leaves none for the profiles either.
        if answered != nil { watch.moved() }
        let info = answered ?? nil
        guard account == profilesAccountGeneration else { return }
        noteProfileLoading(account: account) { $0.account = true }
        if let info {
            if watchLogBase == nil { watchLogBase = WatchLog.account(for: info) }
            learnProfilesAccount(WatchLog.account(for: info))
        }
        // Before put.io is read: the local copy is what the app last saved, so only what changed since counts as
        // this device's change.
        if let id = appliedProfileID, profileBaseline?.id != id, let local = profiles.all.first(where: { $0.id == id }) {
            profileBaseline = ProfileBaseline(local)
        }
        let read = await Self.value(watching: watch, limit: profilesLoadLimit) { [weak self] in
            await self?.profiles.refresh(now: now) { [weak self] read, total in
                watch.moved()
                self?.noteProfileLoading(account: account) { $0.read(read, of: total) }
            } ?? false
        } ?? false
        guard account == profilesAccountGeneration else { return }
        await followDemotedMain(now: now)
        guard account == profilesAccountGeneration else { return }

        var madeMain = false
        if profiles.all.isEmpty {
            // Unread, or a profile file put.io has couldn't be read: put.io may have a main profile already, so none
            // is made blind; the next start tries again.
            guard read, profiles.unreadableInPutio.isEmpty else { return }
            // The first time: everything the app has becomes the main profile's, the ratings made signed out too.
            let given = signedOutRatings
            // Guest in use (picked on "Couldn't load your profiles."): nothing of its session goes into the main
            // profile, which starts with the defaults.
            let guest = isGuest
            let main = signedOutRatingsForFirstMain(
                Profile(name: info?.username ?? "Me", icon: .popcorn, isMain: true,
                        settings: guest ? AppSettings.defaults.personal : settings.personal, now: now),
                given: given)
            guard let first = guest ? main : await capture(into: main, baseline: nil, now: now)?.profile,
                  account == profilesAccountGeneration else { return }
            // As the profile is kept here (before its upload): what it took is no longer the device's, so a sign-out
            // and a second account meanwhile get none of it, and a kill mid-upload leaves no stale copy.
            signedOutRatingsGiven(given)
            giveEarlyRatingAsks(to: first.id)
            await profiles.add(first)
            madeMain = true
        } else if let id = appliedProfileID, let local = profiles.all.first(where: { $0.id == id }) {
            // What changed here since its last save (the app may have quit first) goes into its profile.
            if let captured = await capture(into: local, baseline: profileBaseline, now: now)?.profile,
               account == profilesAccountGeneration, !captured.sameContent(as: local) {
                await profiles.save(captured, now: now)
            }
        } else if appliedProfileID == nil, profiles.rememberedID == nil, !hasUnclaimedHistory, !historyClaimed,
                  givenHistory(account: profilesAccountKey) == nil, await deviceHasHistory(),
                  account == profilesAccountGeneration, appliedProfileID == nil, !hasUnclaimedHistory, !historyClaimed {
            // A device that never had profiles joins: what it has waits for the first pick, which gives it to a
            // profile (`claimHistory`; the main profile when nobody takes it). Until then it's nobody's.
            holdUnclaimedHistory()
        }
        // (A profile applied here that's gone from put.io: what the app holds of it is replaced below.)
        guard account == profilesAccountGeneration, !profiles.all.isEmpty else { return }

        // Picked on Who's watching? meanwhile (from this device's copies): that pick stands. With the history
        // unclaimed nothing is applied: the pick decides whose it is.
        if !profilePicked, !hasUnclaimedHistory {
            let remembered = asksWhoIsWatchingEveryLaunch ? rememberedKidsID : profiles.rememberedID
            let main = profiles.all.first(where: \.isMain) ?? profiles.all.first
            // The main profile made from this device's data is applied on every device (Who's watching? asks once
            // anyway); otherwise iPhone, iPad and Mac go on as the profile picked last, or as main until one is.
            // Apple TV keeps what it holds until the pick.
            let pick = madeMain ? main
                : asksWhoIsWatchingEveryLaunch ? remembered.flatMap { id in profiles.all.first { $0.id == id } }
                : remembered.flatMap { id in profiles.all.first { $0.id == id } } ?? main
            if let pick {
                if remembered != nil, !madeMain { profilePicked = true }
                let generation = profileGeneration
                // Positions this device played as the main profile that put.io wasn't sent yet: sent first.
                if pick.isMain, appliedIsMain { await library.sendPending() }
                // A profile picked meanwhile stands.
                if generation == profileGeneration, account == profilesAccountGeneration {
                    await apply(pick, remember: remembered != nil && !madeMain)
                }
            }
        }
        guard account == profilesAccountGeneration else { return }
        profileLoadingSteps.done = true
        profileLoading = .ready
        profilesStarted = true
        // Not while the history is nobody's: there's no profile to save (the first pick starts it).
        if !hasUnclaimedHistory { startProfileSaveLoop() }
    }

    /// The main profile the app holds lost to another device's made at the same time (`Profiles.demotedMains`): it's
    /// a normal profile now, so the app holds it as one (put.io's watch state is the main profile's), and Who's
    /// watching? decides again.
    func followDemotedMain(now: Date = Date()) async {
        // Not mid-video (a later check does it).
        guard appliedIsMain, applyingProfile == 0, !isPlaying(now: now), let id = appliedProfileID,
              let profile = profiles.all.first(where: { $0.id == id }), !profile.isMain else { return }
        profilePicked = false
        await apply(profile, remember: false)
    }

    private func startProfileSaveLoop() {
        profileSaveLoop?.cancel()
        profileSaveLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { return }
                await self.saveActiveProfileIfChanged(throttled: true)
            }
        }
    }

    /// put.io is going away (signed out, or another account), before the library drops its files: the applied
    /// profile's last changes go into its local copy (sent by the next refresh after signing in to that account again),
    /// and the app is one person again, the main profile, without put.io's watch state (that account's).
    func leaveProfiles(now: Date = Date()) {
        guard profiles.isEnabled else { return }
        profilesAccountGeneration += 1
        // The history that waited for a pick is the app's own again; the next account's start decides anew.
        if hasUnclaimedHistory {
            releaseUnclaimedHistory()
            library.holdSharedWatchState(false)
        }
        // That account's log of recent plays isn't the next one's.
        watchLogBase = nil
        if let id = appliedProfileID, applyingProfile == 0, let local = profiles.all.first(where: { $0.id == id }) {
            let captured = captureNow(into: local, baseline: profileBaseline, now: now,
                                      followed: episodeAlerts.hasLoaded ? episodeAlerts.followed : nil,
                                      searches: nil, subtitleChoices: nil).profile
            if !captured.sameContent(as: local) { profiles.keep(captured) }
        }
        if !appliedIsMain { resetToMainOrDefaults(profiles.all.first(where: \.isMain), withoutPutio: true) }
        // The ratings (in the local copy now) aren't the next account's: `configureProfiles` puts the next one's in
        // place. Not kept as none on the device either: that copy says whose they are, and is this account's again.
        ratings = [:]
        ratingsVersion += 1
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
        // put.io going away: main's positions owed to it stay kept for when this account signs in again.
        let generation = applyNow(profile, remember: false, restoringUnsent: !withoutPutio)
        if main == nil {
            appliedProfileID = nil
            recordApplied()
            keepRatingsOnDevice()
            lastSavedProfile = nil
            profileBaseline = nil
        }
        profileReset = Task { await finishApplying(profile, generation: generation, restoringUnsent: !withoutPutio) }
    }

    /// At launch: the app's state may be a profile's it can't be holding (another account's, or signed out while it
    /// was another profile, e.g. the token not restored from a backup), or an apply the app quit in the middle of.
    /// Then it starts as one person with the defaults, before anything can capture that state into a profile.
    func resetStaleProfileAtLaunch(record: (account: String, id: String, isMain: Bool)?, account: String?) {
        // Guest's session is over with the app: the next launch starts clean, and Who's watching? asks.
        let stale = record.map { $0.id == Profile.guestID || (!$0.isMain && $0.account != account) } ?? false
        guard stale || userDefaults.bool(forKey: Self.applyPendingKey) else { return }
        // Nothing of this device's is left to give a profile.
        userDefaults.removeObject(forKey: Self.unclaimedHistoryKey)
        resetToMainOrDefaults(nil, withoutPutio: true)
    }

    /// put.io was connected, disconnected or changed account (from `rebuild`, only then; `leaveProfiles` ran first).
    func configureProfiles(accountChanged: Bool) {
        profilesAccountGeneration += 1
        profilesStart = nil
        profileSaveLoop?.cancel()
        profileSaveLoop = nil
        profilesStarted = false
        profileLoading = .idle
        profilePicked = false
        if accountChanged { historyClaimed = false }
        watchLogBase = nil
        profilesAccountKey = tokens.read(.putio).map { Self.profilesAccountKey(token: $0, defaults: userDefaults) }
        profiles.configure(store: putio.map { ProfileStore(putio: $0) }, account: profilesAccountKey)
        if accountChanged {
            // What the app holds (the main profile, after `leaveProfiles`) is this account's only if it was its.
            appliedProfileID = Self.appliedRecord(in: userDefaults).flatMap { record in
                record.account == profilesAccountKey && record.isMain == appliedIsMain ? record.id : nil
            }
            appliedIsKids = appliedProfileID != nil && Self.appliedRecordIsKids(in: userDefaults)
            // Unlike the watch state (the device's own becomes main's), ratings never go from one account to another.
            useAccountsRatings()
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
        // What this device gave away, and main's positions put.io wasn't sent yet, recorded under the key used until now.
        for base in [Self.givenHistoryKey, Self.mainUnsentKey] {
            guard let old, let data = userDefaults.data(forKey: "\(base).\(old)") else { continue }
            if userDefaults.data(forKey: "\(base).\(learned)") == nil { userDefaults.set(data, forKey: "\(base).\(learned)") }
            userDefaults.removeObject(forKey: "\(base).\(old)")
        }
        profilesAccountKey = learned
        let record = Self.appliedRecord(in: userDefaults)
        if let record, record.account == old {
            recordApplied()
        } else if appliedProfileID == nil, let record, record.account == learned, record.isMain == appliedIsMain {
            // Signed in again to the account the app held a profile of (with a new token): its ratings too.
            appliedProfileID = record.id
            appliedIsKids = Self.appliedRecordIsKids(in: userDefaults)
            if let local = profiles.all.first(where: { $0.id == record.id }) {
                ratings = TitleRatings.merged(local.ratings, ratings)
                ratingsVersion += 1
            }
        }
        // The ratings kept here are this account's, under its key now.
        keepRatingsOnDevice()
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

/// What a piece of work gave, once it finished (`AppModel.value(by:_:)`).
@MainActor
private final class ValueBox<T> {
    var value: T?
    var done = false
}

/// When put.io's profiles last got a step further while they're read at the start (`AppModel.value(watching:…)`).
@MainActor
final class LoadWatch {
    private(set) var last = ContinuousClock.now
    func moved() { last = .now }
}

/// One wait that ends at whichever comes first (`AppModel.wait(for:atMost:)`).
@MainActor
private final class WaitGate {
    var continuation: CheckedContinuation<Void, Never>?
    var tasks: [Task<Void, Never>] = []

    func open() {
        continuation?.resume()
        continuation = nil
        for task in tasks { task.cancel() }
    }
}
