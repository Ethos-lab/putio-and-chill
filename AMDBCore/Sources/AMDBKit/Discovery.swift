import AMDBCore
import Foundation
import Observation

/// Watchlist, newest first, the same on every device signed in to the same iCloud: each save and removal goes into a
/// synced Keychain item (`MyListLog`), and the list is what that log says. Kept on this device too (`LocalStore`),
/// which is all there is without `synced` (demo mode, tests).
@Observable @MainActor
public final class MyList {
    public private(set) var items: [SavedTitle] = []
    /// The synced item: `MyListLog.account` for the main profile (and without profiles), "mylist.<profileID>" for another.
    @ObservationIgnored public private(set) var account: String
    /// Saves and removals not shown (by title id, up to the date given): this device's history given to another
    /// profile. The synced item keeps them (other devices share it); a later change to the title shows again.
    @ObservationIgnored public private(set) var hidden: [String: Date] = [:]
    /// Bumped whenever the list or its log may have changed (the profile's 30-second check captures only after one).
    @ObservationIgnored public private(set) var version = 0
    /// The built-in Guest's list (`use(…keepsNothing:)`): always empty, nothing saved or synced.
    @ObservationIgnored public private(set) var keepsNothing = false
    @ObservationIgnored private let store: LocalStore
    @ObservationIgnored private let synced: (any WatchLogStore)?
    @ObservationIgnored private let now: () -> Date

    public init(store: LocalStore, synced: (any WatchLogStore)? = nil, account: String = MyListLog.account,
                now: @escaping () -> Date = Date.init) {
        self.store = store
        self.synced = synced
        self.account = account
        self.now = now
    }

    public func load() async {
        guard !keepsNothing else { return }
        let account = account
        let saved = await store.snapshot.myList
        // Another profile's list was put in place meanwhile: these titles were the old one's.
        guard account == self.account else { return }
        items = saved
        version &+= 1
        await sync()
    }

    /// The list as dated changes (the synced log, plus titles here it never heard of): what a profile keeps.
    public func changes() -> [MyListChange] {
        let stored = synced.map { MyListLog.decode($0.read(account: account)) } ?? []
        return shown(MyListLog.merged(stored, MyListLog.untracked(items, in: stored), now: now()))
    }

    /// Hides these changes from here on (`hidden`); the list shows without them at the next `use`, `load` or sync.
    public func hide(_ changes: [String: Date]) {
        hidden = changes
        version &+= 1
    }

    private func shown(_ log: [MyListChange]) -> [MyListChange] {
        guard !hidden.isEmpty else { return log }
        return log.filter { change in hidden[change.title.id].map { change.at > $0 } ?? true }
    }

    /// Switches to another person's list (a profile's): its synced item, with `changes` (the profile's copy) merged
    /// in so the list shows at once, even before iCloud Keychain brings the item to this device. `keepsNothing`: the
    /// built-in Guest's, empty, with no synced item read or written.
    public func use(account: String, changes: [MyListChange], keepsNothing: Bool = false) async {
        self.account = account
        self.keepsNothing = keepsNothing
        version &+= 1
        if keepsNothing {
            items = []
        } else if let synced {
            let stored = MyListLog.decode(synced.read(account: account))
            let log = MyListLog.merged(stored, changes, now: now())
            if log != stored, let data = MyListLog.encode(log) { synced.write(data, account: account) }
            items = MyListLog.titles(shown(log))
        } else {
            items = MyListLog.titles(shown(MyListLog.merged(changes, [], now: now())))
        }
        let snapshot = items
        await store.update { $0.myList = snapshot }
    }

    public func contains(_ item: CatalogItem) -> Bool { items.contains { $0.id == SavedTitle(item).id } }

    public func toggle(_ item: CatalogItem) async {
        guard !keepsNothing else { return }
        let saved = SavedTitle(item)
        let removing = items.contains { $0.id == saved.id }
        if removing {
            items.removeAll { $0.id == saved.id }
        } else {
            items.insert(saved, at: 0)
        }
        await save(MyListChange(title: saved, at: now(), removed: removing))
    }

    /// Reads what the other devices saved and removed (launch, the app coming back). Guest's: nothing to read.
    public func sync() async {
        guard !keepsNothing else { return }
        await save(nil)
    }

    /// Merges this device's list and `change` with the shared log, writes the log back if that changed it, and makes
    /// the list (here and in `LocalStore`) what the log says.
    private func save(_ change: MyListChange?) async {
        version &+= 1
        guard let synced else {
            let snapshot = items
            await store.update { $0.myList = snapshot }
            return
        }
        let stored = MyListLog.decode(synced.read(account: account))
        let log = MyListLog.merged(stored, MyListLog.untracked(items, in: stored) + (change.map { [$0] } ?? []), now: now())
        if log != stored, let data = MyListLog.encode(log) { synced.write(data, account: account) }
        items = MyListLog.titles(shown(log))
        let snapshot = items
        await store.update { $0.myList = snapshot }
    }
}

/// One save to or removal from My List, as the user's devices tell each other about it.
public struct MyListChange: Codable, Sendable, Equatable {
    public var title: SavedTitle
    public var at: Date
    public var removed: Bool
    public init(title: SavedTitle, at: Date, removed: Bool) { self.title = title; self.at = at; self.removed = removed }
}

/// The shared My List: the newest change per title. Removals are kept for `keepRemovals`, so another device's older
/// copy of the list can't bring a removed title back.
public enum MyListLog {
    public static let account = "mylist"
    static let keepRemovals: TimeInterval = 90 * 86_400

    /// Newest change per title, newest first, without removals older than `keepRemovals`.
    public static func merged(_ a: [MyListChange], _ b: [MyListChange], now: Date) -> [MyListChange] {
        var newest: [String: MyListChange] = [:]
        for change in a + b where (newest[change.title.id]?.at ?? .distantPast) < change.at { newest[change.title.id] = change }
        return newest.values.filter { !$0.removed || now.timeIntervalSince($0.at) < keepRemovals }
            .sorted { ($0.at, $0.title.id) > ($1.at, $1.title.id) }
    }

    /// Saved titles, newest first.
    static func titles(_ log: [MyListChange]) -> [SavedTitle] { log.filter { !$0.removed }.map(\.title) }

    /// Titles on this device the log has never heard of (saved before syncing, or the item was reset): they join as
    /// saves from long ago, in their order, so any removal made since wins over them.
    static func untracked(_ items: [SavedTitle], in log: [MyListChange]) -> [MyListChange] {
        let known = Set(log.map(\.title.id))
        return items.enumerated().filter { !known.contains($0.element.id) }.map { index, title in
            MyListChange(title: title, at: Date(timeIntervalSince1970: TimeInterval(items.count - index)), removed: false)
        }
    }

    static func encode(_ log: [MyListChange]) -> Data? { try? JSONEncoder().encode(log) }
    static func decode(_ data: Data?) -> [MyListChange] {
        data.flatMap { try? JSONDecoder().decode([MyListChange].self, from: $0) } ?? []
    }
}

public enum Mood: String, CaseIterable, Sendable, Identifiable {
    case anything, laugh, thrill, feelGood, mindBending, cry, scare

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .anything: "Anything"
        case .laugh: "Laugh"
        case .thrill: "Thrill"
        case .feelGood: "Feel good"
        case .mindBending: "Mind-bending"
        case .cry: "Cry"
        case .scare: "Scare me"
        }
    }

    public var emoji: String {
        switch self {
        case .anything: "🎲"
        case .laugh: "😂"
        case .thrill: "⚡️"
        case .feelGood: "🥰"
        case .mindBending: "🌀"
        case .cry: "😢"
        case .scare: "👻"
        }
    }

    /// TMDB genre ids (OR-ed); movie and TV genre lists differ.
    public func genreIDs(for kind: MediaKind) -> [Int] {
        switch (self, kind) {
        case (.anything, _): []
        case (.laugh, _): [35]
        case (.thrill, .tv): [10759, 80]
        case (.thrill, _): [53, 28]
        case (.feelGood, .tv): [10751, 16]
        case (.feelGood, _): [10751, 10749, 16]
        case (.mindBending, .tv): [10765, 9648]
        case (.mindBending, _): [878, 9648]
        case (.cry, _): [18]
        case (.scare, .tv): [9648]
        case (.scare, _): [27]
        }
    }
}

/// Random pick for a mood, avoiding recent repeats. Surprise Me: a well-rated title (TMDB rating ≥ 6.5 with ≥ 500
/// votes) the user hasn't watched. Blast from the Past: one they have, favoring ones they rated well and haven't seen
/// in a while.
@Observable @MainActor
public final class SurpriseModel {
    public enum Mode: Sendable { case surprise, blast }

    /// Lowest TMDB rating a pick can have, and the votes needed for that rating to count.
    public static let minRating = 6.5
    public static let minVotes = 500

    public let mode: Mode
    public private(set) var pick: CatalogItem?
    /// Other good matches for the same mood, offered as "not feeling it?" options.
    public private(set) var alternatives: [CatalogItem] = []
    public private(set) var isRolling = false
    public private(set) var isEmpty = false
    /// Blast from the Past knows of nothing watched (so it says how it learns).
    public private(set) var knowsNothing = false

    @ObservationIgnored private let catalog: any CatalogService
    @ObservationIgnored private let watched: @MainActor () -> [WatchedTitle]
    @ObservationIgnored private let seen: (@MainActor () -> Set<String>)?
    @ObservationIgnored private let admit: (@MainActor ([CatalogItem]) async -> [CatalogItem])?
    @ObservationIgnored private var reserve: [CatalogItem] = []
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let random: (Range<Int>) -> Int
    @ObservationIgnored private var recent: [String] = []
    @ObservationIgnored private var watchedByID: [String: WatchedTitle] = [:]

    public init(catalog: any CatalogService, mode: Mode = .surprise, watched: @escaping @MainActor () -> [WatchedTitle] = { [] },
                seen: (@MainActor () -> Set<String>)? = nil,
                admit: (@MainActor ([CatalogItem]) async -> [CatalogItem])? = nil,
                now: @escaping () -> Date = Date.init, random: @escaping (Range<Int>) -> Int = { Int.random(in: $0) }) {
        self.catalog = catalog
        self.mode = mode
        self.watched = watched
        self.seen = seen
        self.admit = admit
        self.now = now
        self.random = random
    }

    public func roll(kind: MediaKind, mood: Mood) async {
        isRolling = true
        defer { isRolling = false }
        switch mode {
        case .surprise: await rollSurprise(kind: kind, mood: mood)
        case .blast: await rollBlast(kind: kind, mood: mood)
        }
    }

    /// Blast from the Past: what the user did with the pick ("You rated it 8 in 2021").
    public func note(for item: CatalogItem) -> String? {
        guard mode == .blast, let title = watchedByID[item.id] else { return nil }
        return Self.note(title)
    }

    static func note(_ title: WatchedTitle) -> String {
        let year = title.lastSeen.map { Calendar.current.component(.year, from: $0) }
        switch (title.rating, year) {
        case let (rating?, year?): return "You rated it \(rating) in \(year)"
        case let (rating?, nil): return "You rated it \(rating)"
        case let (nil, year?): return "You watched it in \(year)"
        case (nil, nil): return "You've seen it"
        }
    }

    /// Swaps in one of the alternatives; the current pick takes its place in the list.
    public func choose(_ item: CatalogItem) {
        guard let current = pick, item.id != current.id, let index = alternatives.firstIndex(where: { $0.id == item.id }) else { return }
        alternatives[index] = current
        recent = Array((recent + [item.id]).suffix(20))
        pick = item
    }

    private func rollSurprise(kind: MediaKind, mood: Mood) async {
        let genres = mood.genreIDs(for: kind)
        let seen = self.seen?() ?? Set(watched().map(\.id))
        guard let first = try? await catalog.discover(kind, genreIDs: genres, minRating: Self.minRating, minVotes: Self.minVotes, page: 1) else {
            pick = nil
            isEmpty = true
            return
        }
        var items = first.items.filter { !seen.contains($0.id) }
        // A random page of the matches; another (twice at most) when everything on it was watched.
        for _ in 0..<3 {
            let page = random(1..<(min(first.totalPages, 10) + 1))
            if page > 1, let other = try? await catalog.discover(kind, genreIDs: genres, minRating: Self.minRating,
                                                                 minVotes: Self.minVotes, page: page) {
                let unseen = other.items.filter { !seen.contains($0.id) }
                if !unseen.isEmpty { items = unseen; break }
                if other.items.isEmpty { break }
            } else if !items.isEmpty || first.totalPages <= 1 {
                break
            }
        }
        if let admit { items = await admit(items) }
        present(items)
    }

    private func rollBlast(kind: MediaKind, mood: Mood) async {
        let all = watched().filter(\.finished)
        watchedByID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        knowsNothing = all.isEmpty
        let genres = Set(mood.genreIDs(for: kind))
        let matching = all.filter { $0.title.kind == kind && (genres.isEmpty || !genres.isDisjoint(with: $0.title.genreIDs ?? [])) }
        // Favorites first: rated 7 or more (or not rated), and not seen in the last year.
        let yearAgo = now().addingTimeInterval(-365 * 24 * 3600)
        let favorites = matching.filter { ($0.rating ?? 7) >= 7 && ($0.lastSeen.map { $0 < yearAgo } ?? true) }
        var picks = (favorites.isEmpty ? matching : favorites).map(\.item)
        var more = matching.map(\.item)
        if let admit { picks = await admit(picks); more = await admit(more) }
        present(picks, more: more)
    }

    /// Picks one of `items` not picked lately; the alternatives come from the rest of them, then from `more`.
    private func present(_ items: [CatalogItem], more: [CatalogItem] = []) {
        let fresh = items.filter { !recent.contains($0.id) }
        let candidates = fresh.isEmpty ? items : fresh
        guard !candidates.isEmpty else {
            pick = nil
            alternatives = []
            reserve = []
            isEmpty = true
            return
        }
        let chosen = candidates[random(0..<candidates.count)]
        recent = Array((recent + [chosen.id]).suffix(20))
        pick = chosen
        var options = sample(candidates.filter { $0.id != chosen.id && $0.backdropPath != nil }, count: 6)
        let taken = Set(candidates.map(\.id))
        options += sample(more.filter { !taken.contains($0.id) && $0.backdropPath != nil }, count: 6 - options.count)
        alternatives = options
        let shown = Set(options.map(\.id) + [chosen.id])
        reserve = (candidates + more).filter { !shown.contains($0.id) }.reduce(into: [CatalogItem]()) { kept, item in
            if !kept.contains(where: { $0.id == item.id }) { kept.append(item) }
        }
        isEmpty = false
    }

    /// What's been seen changed (the watch history came in, a "Seen it"): a seen pick is replaced by the first unseen
    /// alternative, seen alternatives go, and the same results top the alternatives up again. Surprise Me only.
    public func refilter(seen: Set<String>) {
        guard mode == .surprise, let current = pick else { return }
        alternatives.removeAll { seen.contains($0.id) }
        reserve.removeAll { seen.contains($0.id) }
        if seen.contains(current.id) {
            if !alternatives.isEmpty {
                pick = alternatives.removeFirst()
            } else if let next = reserve.first {
                reserve.removeFirst()
                pick = next
            } else {
                pick = nil
                isEmpty = true
            }
            if let pick { recent = Array((recent + [pick.id]).suffix(20)) }
        }
        while alternatives.count < 6, let index = reserve.firstIndex(where: { $0.backdropPath != nil }) {
            alternatives.append(reserve.remove(at: index))
        }
    }

    private func sample(_ items: [CatalogItem], count: Int) -> [CatalogItem] {
        var pool = items
        var result: [CatalogItem] = []
        while result.count < count, !pool.isEmpty {
            result.append(pool.remove(at: random(0..<pool.count)))
        }
        return result
    }
}
