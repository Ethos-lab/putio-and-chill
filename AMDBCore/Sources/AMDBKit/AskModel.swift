import AMDBCore
import Foundation
import Observation

/// Ask Arcana on the search screen: what was asked, how it was understood, and the titles.
@MainActor @Observable
public final class AskModel {
    /// Apple Intelligence, where there is one: turns a sentence into a request.
    public typealias Planner = @Sendable (String) async throws -> AskRequest

    /// The sentence being shown; nil when nothing was asked.
    public private(set) var text: String?
    public private(set) var isAsking = false
    public private(set) var summary = ""
    public private(set) var sources: [AskSearch.Source] = []
    public private(set) var exact: [CatalogItem] = []
    public private(set) var close: [CatalogItem] = []
    /// Words that couldn't be used, to say so.
    public private(set) var ignored: [String] = []
    public private(set) var canLoadMore = false
    public private(set) var isLoadingMore = false
    /// TMDB couldn't be reached: nothing found yet, or no more could be loaded.
    public private(set) var error: AppError?
    /// The sentence has words only Apple Intelligence could make sense of, and it hasn't been asked.
    public private(set) var couldAskMore = false
    /// Why Apple Intelligence didn't help, when it was asked.
    public private(set) var plannerError: (any Error)?

    @ObservationIgnored private let catalog: any CatalogService
    @ObservationIgnored private let reader: AskReader
    @ObservationIgnored private var search: AskSearch?
    @ObservationIgnored private var request = AskRequest()
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Set by the screen where Apple Intelligence is on.
    @ObservationIgnored public var planner: Planner?

    public init(catalog: any CatalogService, reader: AskReader = AskReader()) {
        self.catalog = catalog
        self.reader = reader
    }

    public var isActive: Bool { text != nil }
    public var titles: [CatalogItem] { exact + close }
    public func looksLikeRequest(_ text: String) -> Bool { reader.looksLikeRequest(text) }

    public func clear() {
        task?.cancel()
        task = nil
        search = nil
        reset()
        text = nil
        isAsking = false
    }

    private func reset() {
        summary = ""; sources = []; exact = []; close = []; ignored = []; error = nil
        canLoadMore = false; isLoadingMore = false; couldAskMore = false; plannerError = nil
    }

    /// Answers the sentence. `usingPlanner` also asks Apple Intelligence about what the words alone don't say.
    public func ask(_ text: String, usingPlanner: Bool) async {
        await run(text) { [weak self, reader, planner] in
            let read = reader.read(text)
            guard usingPlanner, !read.isComplete, let planner else { return read }
            // Without its answer, the words that were understood still find something.
            do { return read.adding(try await planner(text), for: text) } catch {
                if !Task.isCancelled { await self?.note(error) }
                return read
            }
        }
        if self.text == text { couldAskMore = !usingPlanner && planner != nil && !(search?.isUnderstood ?? request.isComplete) }
    }

    private func note(_ error: any Error) { plannerError = error }

    /// "Not that one": compares to another title with the same words.
    public func compare(to item: CatalogItem) async {
        guard let text else { return }
        let request = request
        await run(text, source: item) { request }
    }

    public func retry() async {
        if titles.isEmpty, let text { let request = request; await run(text) { request } } else { await loadMore() }
    }

    private func run(_ text: String, source: CatalogItem? = nil, _ makeRequest: @escaping @Sendable () async -> AskRequest) async {
        task?.cancel()
        self.text = text
        reset()
        isAsking = true
        let catalog = catalog, reader = reader
        let task = Task {
            do {
                let request = await makeRequest()
                try Task.checkCancellation()
                self.request = request
                let search = try await AskSearch.start(request, catalog: catalog, source: source, reader: reader)
                let first = try await search.next()
                let more = await search.hasMore
                try Task.checkCancellation()
                self.search = search
                summary = search.summary
                sources = search.sources
                ignored = search.ignored
                exact = first.exact
                close = first.close
                canLoadMore = more
                isAsking = false
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error as? AppError ?? .transport(error.localizedDescription)
                isAsking = false
            }
        }
        self.task = task
        await task.value
    }

    public func loadMore() async {
        guard let search, canLoadMore, !isLoadingMore, !isAsking else { return }
        isLoadingMore = true
        error = nil
        do {
            let batch = try await search.next()
            let more = await search.hasMore
            guard search === self.search else { return }
            exact += batch.exact
            close += batch.close
            canLoadMore = more
        } catch {
            guard search === self.search else { return }
            self.error = error as? AppError ?? .transport(error.localizedDescription)
        }
        isLoadingMore = false
    }
}
