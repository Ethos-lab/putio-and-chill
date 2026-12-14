import AMDBCore
import Foundation

/// "Your rating": the applied profile's own ratings (`ratings`), 1–10 per movie or episode by `TitleMarks.key`. They
/// go into the profile file with the profile's other changes (`captured`, `applyNow`, `adoptChangesFromElsewhere`)
/// and nowhere else: never to put.io's other files, IMDb or any server. Whether to ask after watching is per profile
/// and per device (`ratingAsks`, in the local store).
extension AppModel {
    /// Titles asked about kept per profile on this device: the newest.
    static let maxRatingAsks = 500
    /// The `ratingAsks` key of the asks made while signed out (this device's own, like `signedOutRatings`).
    static let signedOutRatingAsks = "signed-out"

    /// The profile's rating of a title (`TitleMarks.key`), 1–10; nil when it has none (or cleared it).
    public func rating(for key: String) -> Int? { ratings[key]?.value }

    /// The profile's IMDb rating of a movie or show, from its IMDb history (read-only; shown when the profile has no
    /// rating of its own).
    public func imdbHistoryRating(for item: CatalogItem) -> Int? { watchHistory.rating(for: item) }

    /// Rates a title (`TitleMarks.key`) 1–10, or clears its rating (nil: kept as a dated clear, so an older copy of the
    /// profile can't bring the rating back). A value outside 1–10, or a key that isn't a title's, changes nothing.
    /// Kept on the device at once and saved with the profile.
    public func rate(key: String, value: Int?, now: Date = Date()) {
        // The built-in Guest keeps no ratings.
        guard !isGuest else { return }
        if let value, !TitleRatings.values.contains(value) { return }
        guard TitleMarks.parse(key) != nil else { return }
        // The same again (Save with the rating it had) is no change to save.
        if let current = ratings[key], current.value == value { return }
        var at = ProfileFile.rounded(now)
        // This change is the newest whatever the clock says (a rating from another device dated later, say).
        if let current = ratings[key], current.at >= at { at = ProfileFile.rounded(current.at.addingTimeInterval(0.001)) }
        ratings[key] = TitleRating(value: value, at: at)
        ratingsChanged()
        let previous = ratingsSave
        ratingsSave = Task {
            await previous?.value
            await saveActiveProfileIfChanged(now: now)
        }
    }

    /// Whether to ask how a title was, after it was watched: the profile's setting is on, it has no rating of the
    /// title (nor cleared one), and this device didn't ask this profile about it before.
    public func shouldAskToRate(key: String) -> Bool {
        guard !isGuest, settings.askForRating, TitleMarks.parse(key) != nil, ratings[key] == nil else { return false }
        return ratingAsks[ratingAsksProfile]?[key] == nil
    }

    /// This device asked the profile about a title (`shouldAskToRate` is false for it from now on, here).
    public func markAsked(key: String, now: Date = Date()) {
        guard !isGuest else { return }
        let profile = ratingAsksProfile
        var asked = ratingAsks[profile] ?? [:]
        asked[key] = now
        ratingAsks[profile] = Self.newestAsks(asked)
        keepRatingsOnDevice()
    }

    /// The newest `maxRatingAsks` of a profile's asks.
    static func newestAsks(_ asked: [String: Date]) -> [String: Date] {
        guard asked.count > maxRatingAsks else { return asked }
        let newest = asked.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(maxRatingAsks)
        return Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
    }

    /// A profile was deleted (here or on another device): this device's asks of it go. (Those of another account's
    /// profiles stay: only a profile this account's list had and lost is known to be gone.)
    func forgetRatingAsks(of id: String) {
        guard ratingAsks.removeValue(forKey: id) != nil else { return }
        keepRatingsOnDevice()
    }

    /// The first profile, made from this device's data (the main profile): what was asked signed out and what was
    /// asked before any profile was asked of it. Its ratings came along (`signedOutRatingsForFirstMain`).
    func giveEarlyRatingAsks(to id: String) {
        let early = [Self.signedOutRatingAsks, ""].compactMap { ratingAsks.removeValue(forKey: $0) }
        guard !early.isEmpty else { return }
        let asked = early.reduce(ratingAsks[id] ?? [:]) { $0.merging($1) { max($0, $1) } }
        ratingAsks[id] = Self.newestAsks(asked)
        keepRatingsOnDevice()
    }

    /// Whose asks count now: signed out, this device's own (`signedOutRatingAsks`); signed in, the applied profile's
    /// ("" before any profile).
    var ratingAsksProfile: String {
        profilesAccountKey == nil ? Self.signedOutRatingAsks : appliedProfileID ?? ""
    }

    /// The first main profile, made from this device's data (`seen`, My List): the ratings made signed out (`given`, a
    /// copy taken before the profile is captured) go into it too, merged with any it has. The device's own copy then
    /// loses them (`signedOutRatingsGiven`): they're the profile's, and signing out later shows no second, stale copy.
    func signedOutRatingsForFirstMain(_ main: Profile, given: [String: TitleRating]) -> Profile {
        var main = main
        main.ratings = TitleRatings.merged(main.ratings, given)
        return main
    }

    /// The first main profile holds `given` now (`signedOutRatingsForFirstMain`): those leave the device's signed-out
    /// copy. An entry that changed since the copy was taken is newer, and stays.
    func signedOutRatingsGiven(_ given: [String: TitleRating]) {
        let left = signedOutRatings.filter { given[$0.key] != $0.value }
        guard left.count != signedOutRatings.count else { return }
        signedOutRatings = left
        // Signed out meanwhile: what shows is that copy, which loses them too.
        if profilesAccountKey == nil {
            ratings = left
            ratingsVersion += 1
        }
        keepRatingsOnDevice()
    }

    /// `ratings` changed: the 30-second check captures, and the device keeps them.
    func ratingsChanged() {
        ratingsVersion += 1
        keepRatingsOnDevice()
    }

    /// Writes the ratings (as the applied profile's of this put.io account; signed out, as this device's own) and the
    /// asks to the local store, after any write before.
    func keepRatingsOnDevice() {
        let account = profilesAccountKey
        let held = HeldRatings(profileID: appliedProfileID, ratings: ratings, account: account)
        if account == nil { signedOutRatings = ratings }
        let signedOut = signedOutRatings
        let asks = ratingAsks
        let previous = ratingsKept
        let store = store
        ratingsKept = Task {
            await previous?.value
            await store.update { state in
                if account != nil { state.heldRatings = held }
                state.signedOutRatings = signedOut
                state.ratingAsks = asks
            }
        }
    }

    /// put.io signed in, out or to another account (`configureProfiles`): the ratings are that account's, never the
    /// one's before. Those of its profile the app holds (its copy here; the start applies the profile picked), none
    /// before one is; signed out, this device's own (`signedOutRatings`), which go to an account's profile only as
    /// part of its first main profile (`signedOutRatingsForFirstMain`).
    func useAccountsRatings() {
        if profilesAccountKey == nil {
            ratings = signedOutRatings
        } else {
            ratings = appliedProfileID.flatMap { id in profiles.all.first { $0.id == id } }?.ratings ?? [:]
        }
        ratingsChanged()
    }

    /// The ratings the app holds once `profile` is applied: its own; for the profile the app already holds, what's
    /// here merged in (newest wins), as `watchState(for:)` does for `seen`.
    func ratings(for profile: Profile) -> [String: TitleRating] {
        holds(profile) ? TitleRatings.merged(profile.ratings, ratings) : profile.ratings
    }
}
