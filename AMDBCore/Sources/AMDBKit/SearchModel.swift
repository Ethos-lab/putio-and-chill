import AMDBCore
import Foundation
import Observation

@Observable @MainActor
public final class SearchModel {
    public var query = "" {
        didSet { if query != oldValue { schedule() } }
    }
    public private(set) var results: [CatalogItem] = []
    public private(set) var isSearching = false
    public private(set) var recent: [String] = []
    /// More TMDB pages exist for the current query; call `loadMore()` when the grid reaches its end.
    public private(set) var canLoadMore = false
    public private(set) var isLoadingMore = false
    /// Why the last search brought nothing (TMDB unreachable); nil once a newer query is typed.
    public private(set) var error: AppError?

    /// Answers sentences ("a movie like Batman") instead of matching titles.
    public let ask: AskModel

    @ObservationIgnored private let askDelay: Duration
    @ObservationIgnored private let engine: LiveSearchEngine<CatalogItem>
    @ObservationIgnored private let store: LocalStore
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let catalog: any CatalogService
    @ObservationIgnored private var pagedQuery = ""
    @ObservationIgnored private var nextPage = 2
    /// Whether searches are kept in Recent Searches (not for the built-in Guest).
    @ObservationIgnored private let remembersSearches: @MainActor () -> Bool

    public init(catalog: any CatalogService, store: LocalStore, debounce: Duration = .milliseconds(250), askDelay: Duration = .milliseconds(450),
                remembersSearches: @escaping @MainActor () -> Bool = { true }) {
        self.store = store
        self.remembersSearches = remembersSearches
        self.catalog = catalog
        self.askDelay = askDelay
        ask = AskModel(catalog: catalog)
        engine = LiveSearchEngine(debounce: debounce) { query in try await catalog.searchMulti(query) }
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var suggestions: [CatalogItem] { Array(results.filter { $0.mediaType != .person }.prefix(6)) }

    public var grid: [CatalogItem] {
        var seen = Set<String>()
        var items: [CatalogItem] = []
        for item in results {
            let expanded = item.mediaType == .person ? item.knownFor.filter { $0.mediaType != .person } : [item]
            for candidate in expanded where seen.insert(candidate.id).inserted { items.append(candidate) }
        }
        return items
    }

    public var releaseQuery: MediaQuery? { trimmed.isEmpty ? nil : .text(trimmed) }

    public func loadMore() async {
        guard canLoadMore, !isLoadingMore, !pagedQuery.isEmpty else { return }
        let query = pagedQuery
        isLoadingMore = true
        defer { isLoadingMore = false }
        guard let page = try? await catalog.searchMulti(query, page: nextPage) else {
            canLoadMore = false
            return
        }
        guard query == pagedQuery else { return }
        var seen = Set(results.map(\.id))
        results += page.items.filter { seen.insert($0.id).inserted }
        nextPage += 1
        canLoadMore = page.hasMore && !page.items.isEmpty
    }

    public func loadRecent() async { recent = await store.snapshot.recentSearches }

    /// A sentence that asks for something is answered while typing, from its words alone; a title stays a title search.
    private func answer(_ text: String, titles: [CatalogItem]) async {
        guard ask.looksLikeRequest(text), !Self.isTitle(text, in: titles) else { return }
        try? await Task.sleep(for: askDelay)
        guard !Task.isCancelled, !ask.isActive else { return }
        await ask.ask(text, usingPlanner: false)
    }

    /// Whether the text is a title TMDB found, or the start of one while it's being typed ("something bor…"). Words that all
    /// make sense as a request ("scary movies") must be the whole title; ones that only might ("dark knight"), part of it.
    static func isTitle(_ text: String, in titles: [CatalogItem], reader: AskReader = AskReader()) -> Bool {
        let plain = AskText.plain(text), complete = reader.read(text).isComplete, outright = reader.asksOutright(text)
        return titles.contains {
            let title = AskText.plain($0.title)
            return title == plain || (!complete && title.hasPrefix(plain)) || (!outright && AskText.contains(title, phrase: plain))
        }
    }

    /// Return, or the Ask Arcana button: Apple Intelligence helps where there is any. A plain title stays a title search
    /// unless the button was pressed.
    public func submit(asking: Bool = false) async {
        let text = trimmed
        guard !text.isEmpty else { return }
        if asking || (ask.looksLikeRequest(text) && !Self.isTitle(text, in: results)),
           ask.text != text || ask.couldAskMore {
            await ask.ask(text, usingPlanner: true)
        }
        await commit()
    }

    public func commit() async {
        guard remembersSearches() else { return }
        await store.addRecentSearch(trimmed)
        await loadRecent()
    }

    private func schedule() {
        task?.cancel()
        let text = trimmed
        error = nil
        ask.clear()
        guard !text.isEmpty else {
            results = []
            isSearching = false
            canLoadMore = false
            pagedQuery = ""
            return
        }
        isSearching = true
        let engine = engine
        task = Task {
            do {
                guard let found = try await engine.results(for: text), !Task.isCancelled else { return }
                results = found
                isSearching = false
                pagedQuery = text
                nextPage = 2
                canLoadMore = !found.isEmpty
                await answer(text, titles: found)
            } catch {
                // A newer query took over: its own search ends the spinner. Otherwise the spinner would never stop.
                guard !Task.isCancelled else { return }
                isSearching = false
                self.error = error as? AppError ?? .transport(error.localizedDescription)
            }
        }
    }
}
