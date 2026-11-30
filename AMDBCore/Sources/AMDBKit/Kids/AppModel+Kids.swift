import AMDBCore
import Foundation

public enum KidsAccess: Sendable, Equatable { case allowed, checking, hidden }

/// A PIN typed on the pad. `noPin`: there's nothing to check it against (`kidsPinState` isn't `set`), which never
/// lets anyone through.
public enum PinCheck: Sendable, Equatable { case correct, wrong(triesLeft: Int), locked(seconds: Int), noPin }

/// Where the parent PIN stands, for the PIN pad on every platform.
public enum KidsPinState: Sendable, Equatable {
    /// The main profile isn't here yet (profiles not read): nothing can be checked or set.
    case notRead
    /// The main profile has no PIN (a Kids profile made on another device, or by an older build).
    case notSet
    /// A PIN exists, readable or not.
    case set

    /// Typed digits can open a gate only against a PIN that exists. Without one, no four digits are a way out.
    public var digitsCanPass: Bool { self == .set }

    /// "Forgot PIN?" (put.io's sign-in with the account this app uses, then a new PIN): once the main profile is here
    /// to keep the new PIN. With no PIN set it's the only way through.
    public var canReset: Bool { self != .notRead }
}

/// "Forgot PIN?": whose put.io account the sign-in was. `couldNotCheck`: put.io didn't answer (offline, an error), so
/// it says nothing about the account.
public enum PutioAccountCheck: Sendable, Equatable { case same, different, couldNotCheck }

/// Kids profiles: what they may see (`kidsVisible`, `kidsAccess`), and the parent PIN. Everything here is a no-op
/// outside a Kids profile.
extension AppModel {
    /// The Kids profile the app holds (nil: an ordinary one, or profiles are off). One whose Kids entry can't be read
    /// still counts (aged 0). Fails closed: when the applied profile's copy isn't here (not read yet) and it was a Kids
    /// profile when it was applied, it counts as a Kids profile aged 0 until its copy is read.
    public var activeKids: Profile? {
        guard profiles.isEnabled, let id = profiles.activeID ?? appliedProfileID else { return nil }
        if let profile = profiles.all.first(where: { $0.id == id }) { return profile.isKids ? profile : nil }
        guard id == appliedProfileID, appliedIsKids else { return nil }
        var missing = Profile(id: id, name: "", icon: .paw, isMain: false, settings: settings.personal, now: .distantPast)
        missing.unreadKids = Data()
        return missing
    }

    public var isKidsActive: Bool { activeKids != nil }

    public func kidsAge(now: Date = Date()) -> Int? { activeKids?.kidsAge(on: now) }

    /// Outside a Kids profile always allowed; inside, allowed only once the rating is known and fits the age.
    public func kidsAccess(_ ref: TitleRef?) -> KidsAccess {
        guard let age = kidsAge() else { return .allowed }
        return access(ref, age: age)
    }

    private func access(_ ref: TitleRef?, age: Int) -> KidsAccess {
        guard let ref else { return .hidden }
        switch certifications.answer(for: ref) {
        case .unknown: return .checking
        case let .known(rating): return KidsFilter.allows(rating: rating, age: age) ? .allowed : .hidden
        }
    }

    /// People are always shown (their credits are filtered on their page).
    public func kidsAllows(_ item: CatalogItem) -> Bool {
        item.mediaType == .person || kidsAccess(TitleRef(item)) == .allowed
    }

    public func kidsVisible<T>(_ values: [T], ref: (T) -> TitleRef?) -> [T] {
        guard let age = kidsAge() else { return values }
        return values.filter { access(ref($0), age: age) == .allowed }
    }

    public func kidsVisible(_ items: [CatalogItem]) -> [CatalogItem] {
        guard let age = kidsAge() else { return items }
        return items.filter { $0.mediaType == .person || access(TitleRef($0), age: age) == .allowed }
    }

    /// A Kids profile is still looking up the rating of one of `values` (a list then holds its "nothing here" text,
    /// its count and its paging until they're in). Always false outside a Kids profile.
    public func kidsChecking<T>(_ values: [T], ref: (T) -> TitleRef?) -> Bool {
        guard let age = kidsAge() else { return false }
        return values.contains { access(ref($0), age: age) == .checking }
    }

    public func kidsChecking(_ items: [CatalogItem]) -> Bool { kidsChecking(items) { TitleRef($0) } }

    /// Library files: matched ones only, by their movie's or show's rating.
    public func kidsVisible(_ entries: [LibraryEntry]) -> [LibraryEntry] { kidsVisible(entries) { TitleRef($0.match) } }

    public func kidsVisible(_ cards: [WatchingCard]) -> [WatchingCard] { kidsVisible(cards, ref: \.titleRef) }

    /// `kidsVisible` once every rating is known (Surprise Me, Top Shelf, Siri): waits for the lookups.
    public func kidsAllowed(_ items: [CatalogItem]) async -> [CatalogItem] {
        guard activeKids != nil else { return items }
        await certifications.ensure(items.compactMap(TitleRef.init))
        return kidsVisible(items)
    }

    /// `kidsVisible(_:ref:)` once every rating is known (Siri, Continue Watching, episode alerts): waits for the
    /// lookups. Outside a Kids profile, `values` unchanged and nothing looked up.
    public func kidsAllowed<T>(_ values: [T], ref: (T) -> TitleRef?) async -> [T] {
        guard activeKids != nil else { return values }
        await certifications.ensure(values.compactMap(ref))
        return kidsVisible(values, ref: ref)
    }

    // MARK: PIN

    /// A PIN exists, readable or not.
    public var hasKidsPin: Bool { kidsPinState == .set }

    public var kidsPinState: KidsPinState {
        guard let main = profiles.all.first(where: \.isMain) else { return .notRead }
        return main.hasKidsPin ? .set : .notSet
    }

    /// `noPin` (nothing to check against) never counts as a try and is never a way through.
    public func checkKidsPin(_ pin: String, now: Date = Date()) -> PinCheck {
        guard kidsPinState.digitsCanPass, let main = profiles.all.first(where: \.isMain) else { return .noPin }
        var attempts = PinAttempts.load(from: userDefaults)
        if let wait = attempts.lockedFor(now: now) { return .locked(seconds: Int(wait.rounded(.up))) }
        let correct = main.kidsPinMatches(pin)
        attempts.record(correct: correct, now: now)
        attempts.save(to: userDefaults)
        if correct { return .correct }
        if let wait = attempts.lockedFor(now: now) { return .locked(seconds: Int(wait.rounded(.up))) }
        return .wrong(triesLeft: PinAttempts.maxWrong - attempts.wrongInARow)
    }

    public func kidsPinLockedSeconds(now: Date = Date()) -> Int? {
        PinAttempts.load(from: userDefaults).lockedFor(now: now).map { Int($0.rounded(.up)) }
    }

    /// Deleting this Kids profile leaves another Kids profile behind: the editor asks for a new PIN first (the PIN is
    /// reset with every Kids profile deleted, and the ones left must not go without one).
    public func deletingNeedsNewKidsPin(_ id: String) -> Bool {
        guard profiles.all.first(where: { $0.id == id })?.isKids == true else { return false }
        return profiles.all.contains { $0.id != id && $0.isKids }
    }

    /// The PIN and its wrong tries are gone, on every device: a dated clear, which wins over any older PIN.
    func clearKidsPin(now: Date) async {
        PinAttempts().save(to: userDefaults)
        guard var main = profiles.all.first(where: \.isMain), main.kidsPin != nil || main.unreadKidsPin != nil else { return }
        main.kidsPin = .cleared(at: ProfileFile.rounded(now))
        main.unreadKidsPin = nil
        profiles.keep(main)
        await profiles.save(main, now: now)
    }

    /// Wrong tries start over: the parent proved who they are ("Forgot PIN?" with the same put.io account).
    public func clearKidsPinAttempts() { PinAttempts().save(to: userDefaults) }

    /// Sets (or replaces) the PIN in the main profile and saves it; wrong tries start over. False: not 4 digits, or
    /// no main profile yet.
    @discardableResult
    public func setKidsPin(_ pin: String, now: Date = Date()) async -> Bool {
        guard var main = profiles.all.first(where: \.isMain), let new = KidsPin.make(pin, now: ProfileFile.rounded(now)) else {
            return false
        }
        main.kidsPin = new
        main.unreadKidsPin = nil
        profiles.keep(main)
        PinAttempts().save(to: userDefaults)
        await profiles.save(main, now: now)
        return true
    }

    /// "Forgot PIN?": whether the token put.io's own sign-in gave belongs to the account this app uses. The token is
    /// only asked who it is, then dropped. Either account not answering is `couldNotCheck`, never `different`.
    public func checkPutioAccount(token: String) async -> PutioAccountCheck {
        guard let putio else { return .couldNotCheck }
        guard let mine = try? await putio.accountInfo(),
              let theirs = try? await factory.makePutio(token).accountInfo() else { return .couldNotCheck }
        return WatchLog.account(for: mine) == WatchLog.account(for: theirs) ? .same : .different
    }
}

extension WatchingCard {
    /// The title a Kids profile checks the rating of: the file's movie or show, or the Up Next card's show.
    public var titleRef: TitleRef? {
        switch self {
        case let .resume(entry): TitleRef(entry.match)
        case let .upNext(next): TitleRef(tmdbID: next.tmdbID, kind: .tv)
        }
    }
}

extension ChartEntry {
    /// The title a Kids profile checks the rating of (nil without a TMDB id: hidden there). The entry's own id, so a
    /// hidden entry never has to load its poster first.
    public var titleRef: TitleRef? { tmdbID.map { TitleRef(tmdbID: $0, kind: kind) } }
}
