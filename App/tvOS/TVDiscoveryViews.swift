import AMDBCore
import AMDBKit
import SwiftUI

/// Cast / crew member: round portrait, details, biography, then what they're known for and everything else.
struct TVPersonView: View {
    let personID: Int
    @Environment(AppModel.self) private var app
    @Environment(TVRouter.self) private var router
    @State private var person: PersonDetail?
    @State private var failed = false
    /// The first title (Known For, else Movies) is selected when the page opens.
    @FocusState private var focusedItem: String?

    var body: some View {
        ScrollView(.vertical) {
            if let person {
                VStack(alignment: .leading, spacing: 40) {
                    HStack(alignment: .top, spacing: 60) {
                        ZStack {
                            Color.white.opacity(0.1)
                            RemoteImage(path: person.profilePath, size: "h632", seed: person.name, alignment: .top)
                        }
                        .frame(width: 320, height: 320)
                        .clipShape(Circle())
                        VStack(alignment: .leading, spacing: 18) {
                            Text(person.name).font(.system(size: 72, weight: .bold)).lineLimit(2)
                            Text(details(person)).font(.system(size: 24, weight: .medium)).foregroundStyle(TVMetrics.secondaryText)
                            if !person.biography.isEmpty {
                                // Just text: focus goes from the header straight to the titles.
                                Text(person.biography).font(.system(size: 24)).lineLimit(7).multilineTextAlignment(.leading)
                                    .foregroundStyle(.white.opacity(0.85))
                                    .frame(maxWidth: 1200, alignment: .leading)
                            }
                        }
                    }
                    .padding(.horizontal, TVMetrics.edge)
                    .padding(.top, 40)

                    // A Kids profile: only titles rated for the child's age, and no shelf when none is.
                    let knownFor = app.kidsVisible(person.knownFor)
                    if !knownFor.isEmpty {
                        TVShelf(title: "Known For") {
                            ForEach(knownFor) { item in
                                TVPosterButton(item: item) { router.open(item) }.focused($focusedItem, equals: item.id)
                            }
                        }
                    }
                    let credits = app.kidsVisible(person.credits)
                    let movies = credits.filter { $0.mediaType == .movie }
                    let shows = credits.filter { $0.mediaType == .tv }
                    if !movies.isEmpty {
                        TVShelf(title: "Movies", trailing: AnyView(count(movies.count))) {
                            ForEach(movies) { item in
                                TVPosterButton(item: item, badge: item.year.map(String.init)) { router.open(item) }
                                    .focused($focusedItem, equals: "movies-" + item.id)
                            }
                        }
                    }
                    if !shows.isEmpty {
                        TVShelf(title: "TV Shows", trailing: AnyView(count(shows.count))) {
                            ForEach(shows) { item in TVPosterButton(item: item, badge: item.year.map(String.init)) { router.open(item) } }
                        }
                    }
                }
                .padding(.bottom, 90)
            } else if failed {
                Text("Couldn't load this person.").foregroundStyle(TVMetrics.secondaryText).padding(TVMetrics.edge)
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 200)
            }
        }
        .defaultFocus($focusedItem, firstTitle, priority: .userInitiated)
        .onChange(of: person?.id) { _, _ in
            // When the page has loaded, put focus on the first title (not up on the tab bar).
            if let firstTitle { Task { try? await Task.sleep(for: .milliseconds(150)); focusedItem = firstTitle } }
        }
        .tvPageBackground()
        .task {
            guard person == nil, let catalog = app.catalog else { return }
            do { person = try await catalog.person(id: personID) } catch { failed = true }
        }
        .toolbar(.hidden, for: .tabBar)
    }

    private var firstTitle: String? {
        guard let person else { return nil }
        if let first = app.kidsVisible(person.knownFor).first { return first.id }
        return app.kidsVisible(person.credits).first { $0.mediaType == .movie }.map { "movies-" + $0.id }
    }

    private func details(_ person: PersonDetail) -> String {
        let born = person.birthday.flatMap { $0.split(separator: "-").first.map { "Born \($0)" } }
        return [person.department, born, person.placeOfBirth].compactMap { $0 }.joined(separator: " · ")
    }

    private func count(_ value: Int) -> some View {
        Text("\(value)").font(.system(size: 22)).foregroundStyle(TVMetrics.secondaryText)
    }
}

/// A film series (TMDB collection), in release order.
struct TVCollectionView: View {
    let collectionID: Int
    @Environment(AppModel.self) private var app
    @Environment(TVRouter.self) private var router
    @State private var collection: CollectionDetail?
    @State private var failed = false

    var body: some View {
        ZStack {
            TVBackdrop(path: collection.flatMap(art), seed: collection?.name ?? "collection")
            ScrollView(.vertical) {
                if let collection {
                    // A Kids profile: only the parts rated for the child's age, numbered as shown.
                    let parts = app.kidsVisible(collection.parts)
                    VStack(alignment: .leading, spacing: 20) {
                        Spacer(minLength: 0)
                        Text(collection.name).font(.system(size: 76, weight: .bold)).lineLimit(2).minimumScaleFactor(0.6)
                        Text(meta(collection)).font(.system(size: 24, weight: .medium)).foregroundStyle(TVMetrics.secondaryText)
                        if showsOwn(collection), !collection.overview.isEmpty {
                            Text(collection.overview).font(.system(size: 26)).foregroundStyle(.white.opacity(0.86)).lineLimit(3)
                                .frame(maxWidth: 1000, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, TVMetrics.edge)
                    .padding(.bottom, 20)
                    .containerRelativeFrame(.vertical, alignment: .bottomLeading) { height, _ in height * 0.52 }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if !parts.isEmpty {
                        TVShelf(title: "In Order") {
                            ForEach(Array(parts.enumerated()), id: \.element.id) { index, item in
                                VStack(alignment: .leading, spacing: 12) {
                                    TVPosterButton(item: item) { router.open(item) }
                                    Text("\(index + 1). \(item.title)").font(.system(size: 21, weight: .semibold)).lineLimit(1)
                                    if let year = item.year { Text(String(year)).font(.system(size: 19)).foregroundStyle(TVMetrics.secondaryText) }
                                }
                                .frame(width: TVMetrics.poster.width, alignment: .leading)
                            }
                        }
                        .padding(.bottom, 60)
                    }
                } else if failed {
                    Text("Couldn't load this collection.").padding(TVMetrics.edge)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 300)
                }
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .task {
            guard collection == nil, let catalog = app.catalog else { return }
            do { collection = try await catalog.collection(id: collectionID) } catch { failed = true }
        }
    }

    private func meta(_ collection: CollectionDetail) -> String {
        let parts = app.kidsVisible(collection.parts)
        let years = parts.compactMap(\.year)
        let span = years.min().map { first in years.max().map { $0 == first ? "\(first)" : "\(first)–\($0)" } ?? "\(first)" }
        let owned = parts.filter { !app.library.matching(tmdbID: $0.tmdbID).isEmpty }.count
        return ["Collection", "\(parts.count) movies", span, owned > 0 ? "\(owned) in your library" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// The collection's own backdrop and overview speak for every part: a Kids profile shows them only when every part
    /// is allowed. Otherwise the backdrop is the first allowed part's, and there's no overview.
    private func showsOwn(_ collection: CollectionDetail) -> Bool {
        app.kidsVisible(collection.parts).count == collection.parts.count
    }

    private func art(_ collection: CollectionDetail) -> String? {
        showsOwn(collection) ? collection.backdropPath : app.kidsVisible(collection.parts).first?.backdropPath
    }
}

/// Surprise Me: pick Movies or Series and a mood; one big pick with its actions (Shuffle and Seen it right after the
/// main one), and alternatives. Something not watched, rated or marked seen yet; with `mode` Blast from the Past,
/// something watched before.
struct TVSurpriseView: View {
    let mode: SurpriseModel.Mode
    @Environment(AppModel.self) private var app
    @State private var model: SurpriseModel?
    @State private var kind: MediaKind = .movie
    @State private var mood: Mood = .anything

    init(mode: SurpriseModel.Mode = .surprise) { self.mode = mode }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 36) {
                ZStack(alignment: .top) {
                    if let pick = shownPick {
                        TVFeatured(item: pick, afterPrimary: AnyView(pickButtons(pick))).id(pick.id)
                    } else {
                        Color.clear.containerRelativeFrame(.vertical) { height, _ in height * 0.84 }
                            .overlay {
                                if model?.isEmpty == true {
                                    Text(emptyText).foregroundStyle(TVMetrics.secondaryText)
                                        .multilineTextAlignment(.center).frame(maxWidth: 1100)
                                } else {
                                    ProgressView()
                                }
                            }
                    }
                    controls
                }
                if let alternatives = model.map({ app.kidsVisible($0.alternatives) }), !alternatives.isEmpty {
                    TVShelf(title: "Not feeling it?") {
                        ForEach(alternatives) { item in
                            TVWideCard(title: item.title, subtitle: item.year.map(String.init), imagePath: item.backdropPath,
                                       seen: mode == .surprise && !app.isGuest ? { seenIt(item) } : nil, goTo: item) {
                                withAnimation(.easeInOut(duration: 0.35)) { model?.choose(item) }
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 90)
        }
        .ignoresSafeArea(edges: .top)
        .tvPageBackground()
        .toolbar(.hidden, for: .tabBar)
        .task {
            guard model == nil, let catalog = app.catalog else { return }
            let app = app
            // A Kids profile: picks only from titles rated for the child's age (waiting for their ratings).
            // Surprise Me skips what was watched, rated or marked seen (`surpriseSeen`), not only what was watched.
            let surprise = SurpriseModel(catalog: catalog, mode: mode, watched: { app.watchedTitles() },
                                         seen: { app.surpriseSeen() }, admit: { await app.kidsAllowed($0) })
            model = surprise
            // The IMDb history is read again when it's stale; Surprise Me's first roll waits for it (3 s at most).
            // What arrives later takes seen titles out (`refilter`).
            let load = Task { await app.loadWatchHistory() }
            await Task.yield()
            if mode == .surprise { await app.waitForWatchHistory() }
            await surprise.roll(kind: kind, mood: mood)
            // Opened before the IMDb history was read: once it's in, again.
            guard mode == .blast, surprise.knowsNothing else { return }
            await load.value
            // Already being read (Home started it): wait for it.
            var waited = 0
            while app.watchHistory.isLoading, waited < 240 {
                try? await Task.sleep(for: .milliseconds(500))
                waited += 1
            }
            if !app.watchedTitles().isEmpty { await surprise.roll(kind: kind, mood: mood) }
        }
        // A roll that started before the profile changed may land after it.
        .task(id: model?.pick?.id) { recheck() }
        // The profile went into or out of Kids (or to another child) while open, or a rating changed: what's shown is
        // checked again, and rolled again when the pick or an alternative isn't allowed now.
        .onChange(of: app.kidsAge()) { recheck() }
        .onChange(of: app.certifications.version) { recheck() }
        // What's seen changed (the watch history came in, a title marked or rated): seen titles go.
        .onChange(of: mode == .blast ? Set<String>() : app.surpriseSeen()) { refilter() }
        // A read that ends adds titles only known once looked up; a roll that started before it may show them.
        .onChange(of: app.watchHistory.isLoading) { _, loading in if !loading { refilter() } }
        .onChange(of: model?.isRolling == true) { _, rolling in if !rolling { refilter() } }
    }

    /// The pick, when the profile may see it (a Kids profile that changed while open: nothing until `recheck` rolls).
    private var shownPick: CatalogItem? {
        model?.pick.flatMap { app.kidsAllows($0) ? $0 : nil }
    }

    /// Surprise Me: a pick or an alternative seen meanwhile is replaced; when nothing is left, rolled again.
    private func refilter() {
        guard mode == .surprise, let model, !model.isRolling, model.pick != nil else { return }
        model.refilter(seen: app.surpriseSeen())
        if model.pick == nil { Task { await model.roll(kind: kind, mood: mood) } }
    }

    private func seenIt(_ item: CatalogItem) {
        app.markSeen(item)
        withAnimation(.easeInOut(duration: 0.35)) { refilter() }
    }

    /// Right after the pick's main button: Shuffle, then (Surprise Me) Seen it.
    @ViewBuilder private func pickButtons(_ pick: CatalogItem) -> some View {
        Button { roll() } label: {
            Label(model?.isRolling == true ? "Shuffling…" : "Shuffle", systemImage: "shuffle").fixedSize()
        }
        .tvPill()
        .accessibilityLabel("Shuffle")
        // Guest keeps no marks: no Seen it.
        if mode == .surprise, !app.isGuest {
            Button { seenIt(pick) } label: { Label("Seen it", systemImage: "eye").fixedSize() }
                .tvPill()
                .accessibilityLabel("Seen it")
        }
    }

    private func recheck() {
        guard let model else { return }
        let shown = (model.pick.map { [$0] } ?? []) + model.alternatives
        guard app.kidsVisible(shown).count != shown.count else { return }
        // Rolled even while a roll is under way: that one admitted with the profile before.
        Task { await model.roll(kind: kind, mood: mood) }
    }

    private var emptyText: String {
        guard mode == .blast else { return "Nothing matched. Try another mood." }
        guard model?.knowsNothing == true else { return "Nothing you've watched fits that mood. Try another." }
        // A Kids profile has no IMDb Watchlist tab (the IMDb account is the parent's): nothing about IMDb.
        if app.isKidsActive { return "Nothing watched yet." }
        return "Nothing watched yet. Blast from the Past picks from your public IMDb ratings and check-ins (connect your "
            + "IMDb profile under IMDb Watchlist) and what you've played here."
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                Text(mode == .blast ? "Blast from the Past" : "Surprise Me").font(.system(size: 40, weight: .bold)).padding(.trailing, 24)
                kindChip("Movies", .movie)
                kindChip("Series", .tv)
                Spacer()
            }
            HStack(spacing: 14) {
                ForEach(Mood.allCases) { option in
                    Button { mood = option; roll() } label: { Text(option.title).lineLimit(1).fixedSize() }
                        .tvChip(selected: mood == option)
                }
            }
            // Why Surprise Me may offer something already seen (IMDb ratings that are private, a list link).
            if mode == .surprise, let problem = app.watchHistory.problem {
                Text(problem).font(.system(size: 22)).foregroundStyle(TVMetrics.secondaryText).lineLimit(1)
            }
            if let pick = shownPick, let note = model?.note(for: pick) {
                Label(note, systemImage: "clock.arrow.circlepath").font(.system(size: 26, weight: .semibold))
            }
        }
        .padding(.horizontal, TVMetrics.edge)
        .padding(.top, 60)
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Keeps the chips readable over bright art.
        .background(LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea())
        .focusSection()
    }

    private func kindChip(_ title: String, _ value: MediaKind) -> some View {
        Button(title) { kind = value; roll() }.tvChip(selected: kind == value)
    }

    private func roll() {
        guard let model, !model.isRolling else { return }
        Task { await model.roll(kind: kind, mood: mood) }
    }
}

/// IMDb Top 250: ranked list on the left, the focused title's art behind it.
struct TVChartView: View {
    @Environment(AppModel.self) private var app
    @Environment(TVRouter.self) private var router
    @State private var kind: MediaKind = .movie
    @State private var models: [MediaKind: ChartModel] = [:]
    @FocusState private var focused: String?

    var body: some View {
        let model = models[kind]
        // A Kids profile: only titles rated for the child's age (by the entry's own TMDB id).
        let entries = app.kidsVisible(model?.entries ?? [], ref: \.titleRef)
        // Ratings still being looked up: a spinner while none shows yet, and (as MDBList pages) no count until every
        // one is known.
        let checking = app.kidsChecking(model?.entries ?? [], ref: \.titleRef)
        let backdrop = focused.flatMap { id in entries.contains { $0.id == id } ? model?.items[id] : nil }?.backdropPath
            ?? entries.first.flatMap { model?.items[$0.id] }?.backdropPath
        ZStack {
            TVBackdrop(path: backdrop, seed: "top250").animation(.easeInOut(duration: 0.4), value: backdrop)
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 26) {
                        TVPageHeader(title: "IMDb Top 250", subtitle: model.map { model in
                            app.isKidsActive && (model.isLoading || checking) ? "Ranked by IMDb users · Lists from Trakt"
                                : "\(entries.count) titles, ranked by IMDb users · Lists from Trakt"
                        })
                        HStack(spacing: 16) {
                            Button("Movies") { kind = .movie }.tvChip(selected: kind == .movie)
                            Button("TV Shows") { kind = .tv }.tvChip(selected: kind == .tv)
                        }
                        .focusSection()
                    }
                    .padding(.bottom, 16)

                    if !app.hasCharts {
                        Text("Top 250 needs a Trakt client ID in Config/Secrets.xcconfig.").foregroundStyle(TVMetrics.secondaryText)
                    } else if let model {
                        // Also while a Kids profile waits for the ratings of every title so far.
                        if (model.isLoading && model.entries.isEmpty)
                            || (entries.isEmpty && checking) {
                            ProgressView().padding(.top, 40)
                        }
                        if model.error != nil { Text("Couldn't load the chart.").foregroundStyle(TVMetrics.secondaryText) }
                        ForEach(entries) { entry in row(entry, model: model) }
                    }
                }
                .padding(TVMetrics.edge)
                .frame(maxWidth: 1100, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: kind) {
            guard app.hasCharts, let catalog = app.catalog else { return }
            let model = models[kind] ?? ChartModel(chart: kind == .tv ? .top250TV : .top250Movies, app: app, catalog: catalog)
            models[kind] = model
            await model.load()
            if let first = app.kidsVisible(model.entries, ref: \.titleRef).first { await model.item(for: first) }
        }
    }

    private func row(_ entry: ChartEntry, model: ChartModel) -> some View {
        let item = model.items[entry.id]
        let owned = entry.tmdbID.map { !app.library.matching(tmdbID: $0).isEmpty } ?? false
        return Button {
            Task { if let item = await model.item(for: entry) ?? item { router.open(item) } }
        } label: {
            HStack(spacing: 26) {
                Text("\(entry.rank)").font(.system(size: 34, weight: .bold).monospacedDigit()).frame(width: 80, alignment: .trailing)
                RemoteImage(path: item?.posterPath, size: "w185", seed: entry.title)
                    .frame(width: 64, height: 96).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.title).font(.system(size: 27, weight: .semibold)).lineLimit(1)
                    Text([entry.year.map(String.init), owned ? "In your library" : nil].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 21)).opacity(0.7)
                }
                Spacer(minLength: 0)
            }
        }
        .tvRow()
        .focused($focused, equals: entry.id)
        .task { await model.item(for: entry) }
    }
}
