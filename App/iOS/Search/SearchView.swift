import AMDBCore
import AMDBKit
import SwiftUI

struct SearchView: View {
    @Environment(AppModel.self) private var app
    @State private var model: SearchModel?
    @State private var trending: [CatalogItem] = []

    var body: some View {
        Group {
            if let model { SearchContent(model: model, trending: trending) } else { Color.clear }
        }
        .ambientBackground()
        .toolbar(.hidden, for: .navigationBar)
        .task {
            guard model == nil, let catalog = app.catalog else { return }
            // Guest's searches aren't remembered.
            let search = SearchModel(catalog: catalog, store: app.store, remembersSearches: { [weak app] in !(app?.isGuest ?? false) })
            if AskAMDB.isAvailable { search.ask.planner = { try await AskAMDB.request(for: $0) } }
            model = search
            await search.loadRecent()
            trending = ((try? await catalog.trending(nil)) ?? []).filter { $0.mediaType != .person }
        }
    }
}

private struct SearchContent: View {
    @Bindable var model: SearchModel
    let trending: [CatalogItem]
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(AppModel.self) private var app
    @FocusState private var focused: Bool

    var body: some View {
        let compact = sizeClass == .compact
        let ask = model.ask
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.6))
                    TextField("Movies, shows, people", text: $model.query)
                        .focused($focused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .onSubmit { Task { await model.submit() } }
                        // Keyboard: ↓ leaves the field for the results below.
                        .onKeyPress(.downArrow) {
                            focused = false
                            KeyNav.shared.move(.down)
                            return .handled
                        }
                        .font(.title3)
                    if model.isSearching { ProgressView() }
                    if !model.query.isEmpty {
                        Button { model.query = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.5))
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear")
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
                .glassRounded(22)

                // Sentences are answered while typing; the button is for the rest, and for what only Apple Intelligence can read.
                if !model.query.trimmingCharacters(in: .whitespaces).isEmpty, !ask.isActive || ask.couldAskMore {
                    Button {
                        focused = false
                        Task { await model.submit(asking: true) }
                    } label: {
                        Label("Ask Arcana", systemImage: "sparkles").font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.glassPill)
                }

                if ask.isActive { answer(ask) }

                if !ask.isActive, let releaseQuery = model.releaseQuery {
                    // A Kids profile never searches releases (no Get there).
                    if !app.isKidsActive {
                        Button {
                            Task { await model.commit() }
                            router.versions = VersionsRequest(query: releaseQuery, target: nil, playNow: [])
                        } label: {
                            Label("Search releases for “\(model.query.trimmingCharacters(in: .whitespaces))”", systemImage: "antenna.radiowaves.left.and.right")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.glassPill)
                    }

                    // A Kids profile: only titles rated for the child's age.
                    let shownGrid = app.kidsVisible(model.grid)
                    if compact {
                        suggestions
                        grid(shownGrid, paged: true)
                    } else {
                        HStack(alignment: .top, spacing: 28) {
                            suggestions.frame(width: 260)
                            grid(shownGrid, paged: true)
                        }
                    }
                    let checking = app.kidsChecking(model.grid)
                    if model.isLoadingMore {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                    if app.isKidsActive {
                        if shownGrid.isEmpty && !model.isSearching && !checking {
                            Text("No titles match.").font(.footnote).foregroundStyle(.secondary)
                        }
                    } else if model.results.isEmpty && !model.isSearching {
                        Text("No titles match. Try “Search releases” for anything TMDB doesn't know.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else if !ask.isActive {
                    // Recent searches are the profile's (kept in its file), but this list is read when Search opens,
                    // not when the profile changes, so it can still be the one before: a Kids profile doesn't show it.
                    if !model.recent.isEmpty, !app.isKidsActive {
                        Text("Recent").font(.headline)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(model.recent, id: \.self) { recent in
                                    Button(recent) { model.query = recent }
                                        .font(.subheadline)
                                        .padding(.horizontal, 14).padding(.vertical, 8)
                                        .background(.white.opacity(0.1), in: Capsule())
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    let popular = app.kidsVisible(trending)
                    if !popular.isEmpty {
                        Text("Popular searches").font(.headline)
                        grid(popular)
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter(sizeClass))
            .padding(.top, 12)
            .padding(.bottom, 120)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { focused = true }
        // Hidden tabs stay mounted: leaving Search puts the keyboard away (it stayed up over the next tab on iPhone,
        // and kept the arrow keys from navigating on a Mac); coming back puts the cursor in the field again.
        .onChange(of: router.tab) { _, tab in
            if tab != .search {
                focused = false
            } else if router.searchPath.isEmpty {
                focused = true
            }
        }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Top suggestions").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 4)
            ForEach(app.kidsVisible(model.suggestions)) { item in
                Button { open(item) } label: {
                    HStack(spacing: 10) {
                        RemoteImage(path: item.posterPath, size: "w92", seed: item.title)
                            .frame(width: 30, height: 45).clipShape(RoundedRectangle(cornerRadius: 4))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title).font(.subheadline.weight(.medium)).lineLimit(1)
                            Text([item.year.map(String.init), item.mediaType == .tv ? "Series" : "Film"].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func grid(_ items: [CatalogItem], paged: Bool = false, more: (() async -> Void)? = nil) -> some View {
        let width = Metrics.poster(sizeClass)
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width + 30), spacing: 12, alignment: .top)],
                         alignment: .leading, spacing: 18) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                Button { open(item) } label: { PosterCard(item: item, width: width) }
                    .buttonStyle(.lift)
                    .posterMenu(item)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .onAppear {
                        // Infinite scroll: fetch the next TMDB page as the last row comes into view.
                        if paged, index >= items.count - 6 { Task { await model.loadMore() } }
                        if let more, index >= items.count - 6 { Task { await more() } }
                    }
            }
            // A Kids profile: a page whose titles are all hidden adds nothing to scroll to, so the grid's end asks for
            // the next one (when it's in view, once the loaded titles' ratings are in, and again after each page).
            if paged, app.isKidsActive, model.canLoadMore, !model.isLoadingMore, !app.kidsChecking(model.grid) {
                KidsPagingSentinel(key: model.grid.count) { await model.loadMore() }
            }
        }
        .animation(.snappy(duration: 0.25), value: items.map(\.id))
    }

    /// Ask Arcana: how the sentence was understood, what matches all of it, then what matches most of it.
    @ViewBuilder private func answer(_ ask: AskModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Label("Ask Arcana", systemImage: "sparkles").font(.headline)
                if ask.isAsking { ProgressView() }
            }
            if !ask.sources.isEmpty {
                Text(AskText.comparison(ask.sources)).font(.subheadline)
            }
            if !ask.summary.isEmpty { Text(ask.summary).font(.footnote).foregroundStyle(.secondary) }
            if let ignored = AskText.ignored(ask.ignored) { Text(ignored).font(.footnote).foregroundStyle(.secondary) }
            // "Batman" could be any of them.
            if ask.sources.count == 1, let others = ask.sources.first.map({ app.kidsVisible($0.others) }), !others.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Text("Or like").font(.footnote).foregroundStyle(.secondary)
                        ForEach(others) { item in
                            Button(AskText.name(item)) { Task { await ask.compare(to: item) } }
                                .font(.subheadline)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(.white.opacity(0.1), in: Capsule())
                                .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)

        // A Kids profile: only titles rated for the child's age.
        let exact = app.kidsVisible(ask.exact), close = app.kidsVisible(ask.close)
        let checking = app.kidsChecking(ask.titles)
        if exact.isEmpty, close.isEmpty, !ask.isAsking, !checking, ask.error == nil, !ask.canLoadMore || !app.isKidsActive {
            Text("Nothing matched that. Try saying it a little differently.").font(.footnote).foregroundStyle(.secondary)
            if let problem = ask.plannerError { Text(AskAMDB.explain(problem)).font(.footnote).foregroundStyle(.secondary) }
        }
        if !exact.isEmpty { grid(exact, more: close.isEmpty ? { await ask.loadMore() } : nil) }
        if !close.isEmpty {
            Text(exact.isEmpty ? "Nothing matches all of that. These come close" : "Close matches").font(.headline)
            grid(close, more: { await ask.loadMore() })
        }
        if app.isKidsActive, ask.canLoadMore, !ask.isLoadingMore, ask.error == nil, !checking {
            KidsPagingSentinel(key: ask.titles.count) { await ask.loadMore() }
        }
        if ask.isLoadingMore { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 12) }
        if ask.error != nil {
            VStack(alignment: .leading, spacing: 10) {
                Text(ask.titles.isEmpty ? "Couldn't reach TMDB." : "Couldn't load more.").font(.footnote).foregroundStyle(.secondary)
                Button("Try Again") { Task { await ask.retry() } }.buttonStyle(.glassPill)
            }
        }
    }

    private func open(_ item: CatalogItem) {
        Task { await model.commit() }
        router.open(item)
    }
}
