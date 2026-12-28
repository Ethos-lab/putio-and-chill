import AMDBCore
import AMDBKit
import SwiftUI

/// Apple's own TV search: the system search field and keyboard row at the top, which take dictation from the Siri
/// Remote's microphone, with recent searches or top suggestions next to it. Under it, the grid: popular titles until
/// you type, then results that page in as you scroll.
struct TVSearchView: View {
    @Environment(AppModel.self) private var app
    @State private var model: SearchModel?
    @State private var popular: [CatalogItem] = []

    var body: some View {
        Group {
            if let model { TVSearchContent(model: model, popular: popular) } else { Color.clear }
        }
        .tvPageBackground()
        .task {
            guard model == nil, let catalog = app.catalog else { return }
            // Guest's searches aren't remembered.
            let search = SearchModel(catalog: catalog, store: app.store, remembersSearches: { [weak app] in !(app?.isGuest ?? false) })
            model = search
            await search.loadRecent()
            popular = ((try? await catalog.trending(nil)) ?? []).filter { $0.mediaType != .person }
        }
    }
}

private struct TVSearchContent: View {
    @Bindable var model: SearchModel
    let popular: [CatalogItem]
    @Environment(AppModel.self) private var app
    @Environment(TVRouter.self) private var router

    var body: some View {
        results
            .searchable(text: $model.query, prompt: "Movies, shows, people")
            .searchSuggestions { suggestions }
            .onSubmit(of: .search) { Task { await model.submit() } }
    }

    // MARK: Next to the keyboard: recent searches, or top suggestions

    @ViewBuilder private var suggestions: some View {
        if model.query.isEmpty {
            // Recent searches are read when Search opens, not when the profile changes, so they can still be the
            // profile's before: a Kids profile doesn't show them.
            if !app.isKidsActive {
                ForEach(model.recent.prefix(6), id: \.self) { recent in
                    Label(recent, systemImage: "clock.arrow.circlepath").searchCompletion(recent)
                }
            }
        } else {
            // Picking one fills in its full title; the grid then leads with it. A Kids profile: only titles rated for
            // the child's age.
            ForEach(app.kidsVisible(model.suggestions)) { item in
                Text(item.title).searchCompletion(item.title)
            }
        }
    }

    // MARK: Under the keyboard: popular or results

    private var results: some View {
        let searching = !model.query.trimmingCharacters(in: .whitespaces).isEmpty
        // A Kids profile: only titles rated for the child's age.
        let ask = model.ask
        let loaded = ask.isActive ? ask.exact : searching ? model.grid : popular
        let items = app.kidsVisible(loaded)
        let checking = app.kidsChecking(loaded)
        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 26) {
                HStack(spacing: 24) {
                    Text(ask.isActive ? "Ask Arcana" : searching ? "Results" : "Popular Searches").font(.system(size: 34, weight: .bold))
                    if model.isSearching || ask.isAsking || (checking && items.isEmpty) { ProgressView() }
                    Spacer()
                    // Release search is getting: never in a Kids profile.
                    if searching, !ask.isActive {
                        Button { Task { await model.submit(asking: true) } } label: { Label("Ask Arcana", systemImage: "sparkles") }
                            .tvPill()
                    }
                    if let releaseQuery = model.releaseQuery, !app.isKidsActive, !ask.isActive {
                        Button {
                            Task { await model.commit() }
                            router.open(.versions(TVVersionsRequest(query: releaseQuery, target: nil, playNow: [])))
                        } label: {
                            Label("Search Releases", systemImage: "antenna.radiowaves.left.and.right")
                        }
                        .tvPill()
                    }
                }
                if ask.isActive { answer(ask, exact: items, checking: checking) }
                if searching, !ask.isActive, items.isEmpty, !model.isSearching {
                    if !app.isKidsActive {
                        Text("No titles match \u{201C}\(model.query)\u{201D}. Try Search Releases for anything TMDB doesn't know.")
                            .font(.system(size: 24)).foregroundStyle(TVMetrics.secondaryText)
                    } else if !checking {
                        Text("No titles match.").font(.system(size: 24)).foregroundStyle(TVMetrics.secondaryText)
                    }
                }
                grid(items) { index in
                    if ask.isActive {
                        if ask.close.isEmpty, index >= items.count - 6, ask.canLoadMore { Task { await ask.loadMore() } }
                    } else if searching, index >= items.count - 6, model.canLoadMore { Task { await model.loadMore() } }
                }
                // A Kids profile: a page whose titles are all hidden adds nothing to scroll to, so the grid's end asks for
                // the next one (when it's in view, once the loaded titles' ratings are in, and again after each page).
                if searching, !ask.isActive, app.isKidsActive, model.canLoadMore, !model.isLoadingMore, !checking {
                    KidsPagingSentinel(key: model.grid.count) { await model.loadMore() }
                }
                if ask.isActive { closeMatches(ask, exact: items) }
                if model.isLoadingMore { ProgressView().frame(maxWidth: .infinity) }
            }
            .padding(.horizontal, TVMetrics.edge)
            .padding(.top, 30)
            .padding(.bottom, 90)
        }
        .scrollClipDisabled()
    }

    private func grid(_ items: [CatalogItem], appeared: @escaping (Int) -> Void) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: TVMetrics.poster.width), spacing: 40, alignment: .leading)],
                  alignment: .leading, spacing: 50) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                TVPosterButton(item: item) { open(item) }.onAppear { appeared(index) }
            }
        }
    }

    // MARK: Ask Arcana

    /// How the sentence was understood, and the other titles it could have meant.
    @ViewBuilder private func answer(_ ask: AskModel, exact: [CatalogItem], checking: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !ask.sources.isEmpty { Text(AskText.comparison(ask.sources)).font(.system(size: 28)) }
            if !ask.summary.isEmpty { Text(ask.summary).font(.system(size: 24)).foregroundStyle(TVMetrics.secondaryText) }
            if let ignored = AskText.ignored(ask.ignored) { Text(ignored).font(.system(size: 24)).foregroundStyle(TVMetrics.secondaryText) }
        }
        if ask.sources.count == 1, let others = ask.sources.first.map({ app.kidsVisible($0.others) }), !others.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 20) {
                    Text("Or like").font(.system(size: 24)).foregroundStyle(TVMetrics.secondaryText)
                    ForEach(others) { item in Button(AskText.name(item)) { Task { await ask.compare(to: item) } }.tvPill() }
                }
            }
            .scrollClipDisabled()
            .focusSection()
        }
        if exact.isEmpty, app.kidsVisible(ask.close).isEmpty, !ask.isAsking, !checking, ask.error == nil, !ask.canLoadMore || !app.isKidsActive {
            Text("Nothing matched that. Try saying it a little differently.").font(.system(size: 24)).foregroundStyle(TVMetrics.secondaryText)
        }
    }

    /// What matches most of the sentence, more pages, and a failed load.
    @ViewBuilder private func closeMatches(_ ask: AskModel, exact: [CatalogItem]) -> some View {
        let close = app.kidsVisible(ask.close)
        if !close.isEmpty {
            Text(exact.isEmpty ? "Nothing matches all of that. These come close" : "Close Matches").font(.system(size: 34, weight: .bold))
            grid(close) { index in if index >= close.count - 6, ask.canLoadMore { Task { await ask.loadMore() } } }
        }
        if app.isKidsActive, ask.canLoadMore, !ask.isLoadingMore, ask.error == nil, !app.kidsChecking(ask.titles) {
            KidsPagingSentinel(key: ask.titles.count) { await ask.loadMore() }
        }
        if ask.isLoadingMore { ProgressView().frame(maxWidth: .infinity) }
        if ask.error != nil {
            HStack(spacing: 24) {
                Text(ask.titles.isEmpty ? "Couldn't reach TMDB." : "Couldn't load more.").font(.system(size: 24)).foregroundStyle(TVMetrics.secondaryText)
                Button("Try Again") { Task { await ask.retry() } }.tvPill()
            }
        }
    }

    private func open(_ item: CatalogItem) {
        Task { await model.commit() }
        router.open(item)
    }
}
