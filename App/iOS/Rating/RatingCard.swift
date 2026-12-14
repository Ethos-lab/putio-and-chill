import AMDBCore
import AMDBKit
import SwiftUI

/// What "How was it?" is about: a movie, or one episode of a show (`TitleMarks.key`).
struct RatingPrompt: Identifiable, Equatable {
    /// `TitleMarks.key`: `m:<tmdb>` or `e:<tmdb>:<season>:<episode>`.
    let key: String
    /// The movie, or the episode's show.
    let item: CatalogItem
    var season: Int?
    var episode: Int?
    /// The episode's name when the caller has it (the card looks it up otherwise).
    var episodeName: String?
    /// Opened from the title page on a rating already given: it starts there and offers "Remove rating". Otherwise
    /// it was asked after watching (and counts as asked once shown).
    var editing = false
    /// The profile it's asked for (`Profiles.activeID`; nil signed out): the card shows to and saves for only that one.
    let profile: String?

    var id: String { key }

    /// The movie, or an episode of a show; nil for anything without a title key (a file that isn't matched).
    init?(item: CatalogItem, season: Int? = nil, episode: Int? = nil, episodeName: String? = nil, editing: Bool = false,
          profile: String?) {
        guard let key = TitleMarks.key(tmdbID: item.tmdbID, kind: item.mediaType, season: season, episode: episode) else { return nil }
        self.key = key
        self.item = item
        self.season = item.mediaType == .tv ? season : nil
        self.episode = item.mediaType == .tv ? episode : nil
        self.episodeName = episodeName
        self.editing = editing
        self.profile = profile
    }
}

/// "How was it?": ten choices, 1 to 10, then Save. "Rate on IMDb" saves first, then opens the title's public IMDb
/// page (the episode's, else the show's): a plain link, text only, nothing signed in to or sent to IMDb.
struct RatingCard: View {
    let prompt: RatingPrompt
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var selected: Int?
    @State private var episodeName: String?
    @State private var imdbURL: URL?
    @State private var started = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 6) {
                    Text(titleLine)
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                    Text("How was it?").font(.title2.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(.top, 8)
                choices
                VStack(spacing: 10) {
                    Button { save() } label: { Text("Save").frame(maxWidth: .infinity) }
                        .buttonStyle(.primaryPill)
                        .disabled(selected == nil)
                        .opacity(selected == nil ? 0.5 : 1)
                    // Not from a Kids profile: IMDb's site is the account holder's, and no place for a child.
                    if let imdbURL, !app.isKidsActive {
                        Button { rateOnIMDb(imdbURL) } label: { Text("Rate on IMDb").frame(maxWidth: .infinity) }
                            .buttonStyle(.glassPill)
                    }
                    if prompt.editing, app.rating(for: prompt.key) != nil {
                        Button("Remove rating", role: .destructive) {
                            if isForActiveProfile { app.rate(key: prompt.key, value: nil) }
                            dismiss()
                        }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.poor)
                        .frame(minHeight: 44)
                    }
                    Button(prompt.editing ? "Cancel" : "Not now") { dismiss() }
                        .font(.subheadline).foregroundStyle(.white.opacity(0.7))
                        .frame(minHeight: 44)
                }
                .frame(maxWidth: 360)
                if !prompt.editing {
                    Text("You can turn this off in Settings.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Metrics.gutter(sizeClass) + 4)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Theme.sheet)
        .presentationDetents(detents)
        .formSized()
        .presentationBackground(Theme.sheet)
        .presentationDragIndicator(.visible)
        .onAppear {
            guard !started else { return }
            started = true
            // Another profile was picked since it was asked: not this one's to answer.
            guard isForActiveProfile else {
                dismiss()
                return
            }
            selected = prompt.editing ? app.rating(for: prompt.key) : nil
            episodeName = prompt.episodeName
            // Shown: this device won't ask this profile about it again.
            if !prompt.editing { app.markAsked(key: prompt.key) }
        }
        .task { await load() }
        // The profile changed under the card: it goes, saving nothing.
        .onChange(of: app.profiles.activeID) { _, _ in if !isForActiveProfile { dismiss() } }
    }

    private var isForActiveProfile: Bool { RatingAsk.isStillFor(askedFor: prompt.profile, active: app.profiles.activeID) }

    /// iPhone upright: half height first. On its side (the player usually leaves it so) half height would hide Save:
    /// full height. iPad and Mac: the form sheet.
    private var detents: Set<PresentationDetent> {
        verticalSizeClass == .compact || sizeClass != .compact ? [.large] : [.medium, .large]
    }

    /// The movie, or "Severance · S2 E4 · Episode name".
    private var titleLine: String {
        RatingAsk.titleLine(title: prompt.item.title, season: prompt.season, episode: prompt.episode, episodeName: episodeName)
    }

    /// Two rows of five round buttons, each at least 44 pt.
    private var choices: some View {
        VStack(spacing: 12) {
            ForEach([Array(1...5), Array(6...10)], id: \.self) { row in
                HStack(spacing: 10) {
                    ForEach(row, id: \.self) { value in choice(value) }
                }
            }
        }
    }

    private func choice(_ value: Int) -> some View {
        let isSelected = selected == value
        return Button { selected = value } label: {
            VStack(spacing: 2) {
                Image(systemName: isSelected ? "star.fill" : "star").font(.caption2.weight(.bold))
                Text("\(value)").font(.headline.monospacedDigit())
            }
            .foregroundStyle(isSelected ? .black : .white)
            .frame(width: 52, height: 52)
            .background { if isSelected { Circle().fill(.white) } }
            .glassCircle(when: !isSelected)
            .contentShape(Circle())
        }
        .buttonStyle(.lift)
        .accessibilityLabel("Rate \(value) out of 10")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func save() {
        guard let selected else { return }
        if isForActiveProfile { app.rate(key: prompt.key, value: selected) }
        dismiss()
    }

    /// Saves the rating picked (if any) first, then opens IMDb's page for the title.
    private func rateOnIMDb(_ url: URL) {
        guard isForActiveProfile else {
            dismiss()
            return
        }
        if let selected { app.rate(key: prompt.key, value: selected) }
        openURL(url)
        if selected != nil { dismiss() }
    }

    /// The episode's name and the IMDb page: the movie's; the episode's, else the show's.
    private func load() async {
        guard let catalog = app.catalog else { return }
        if let season = prompt.season, let episode = prompt.episode {
            if episodeName == nil {
                let episodes = (try? await catalog.season(tvID: prompt.item.tmdbID, number: season)) ?? []
                episodeName = episodes.first { $0.number == episode }?.name
            }
            let episodeID = try? await catalog.episodeIMDbID(tvID: prompt.item.tmdbID, season: season, episode: episode)
            if let link = episodeID.flatMap(IMDbLink.titleURL) {
                imdbURL = link
                return
            }
        }
        let detail = try? await catalog.detail(prompt.item.mediaType, id: prompt.item.tmdbID)
        imdbURL = detail?.imdbID.flatMap(IMDbLink.titleURL)
    }
}

private extension View {
    /// iPad and Mac: a form-sized sheet (the Mac app's older systems: the default sheet).
    @ViewBuilder func formSized() -> some View {
        if #available(iOS 18.0, macCatalyst 18.0, *) { presentationSizing(.form) } else { self }
    }

    /// The app's glass, as a circle (the unpicked choices).
    @ViewBuilder func glassCircle(when on: Bool) -> some View {
        if !on {
            self
        } else if #available(iOS 26.0, *) {
            glassEffect(.regular, in: .circle)
        } else {
            background(.ultraThinMaterial, in: Circle()).overlay(Circle().strokeBorder(.white.opacity(0.16)))
        }
    }
}

/// The title page's ratings line: "★ 8 Your rating" (a movie this profile rated; opens the card on it), "Rate" (a
/// movie it watched and hasn't rated), and "★ 8 on IMDb" when it has no rating of its own but its IMDb history has one
/// (read-only). Shows aren't rated as a whole: their page shows only the IMDb one.
struct YourRatingLine: View {
    let item: CatalogItem
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router

    var body: some View {
        let key = TitleMarks.key(tmdbID: item.tmdbID, kind: item.mediaType, season: nil, episode: nil)
        let mine = key.flatMap(app.rating(for:))
        let imdb = mine == nil ? app.imdbHistoryRating(for: item) : nil
        // Guest keeps no ratings: nothing to rate.
        let rate = item.mediaType == .movie && mine == nil && !app.isGuest && isWatched
        if mine != nil || imdb != nil || rate {
            HStack(spacing: 10) {
                if let mine {
                    chip { Text("\(Image(systemName: "star.fill")) \(mine)  Your rating") }
                        .accessibilityLabel("Your rating, \(mine) out of 10")
                }
                if let imdb {
                    Text("\(Image(systemName: "star.fill")) \(imdb) on IMDb")
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Your IMDb rating, \(imdb) out of 10")
                }
                if rate {
                    chip { Label("Rate", systemImage: "star") }
                        .accessibilityLabel("Rate")
                }
            }
        }
    }

    /// Seen: a watched mark for the movie, or a copy of it watched.
    private var isWatched: Bool {
        app.library.hasWatchedMark(tmdbID: item.tmdbID, kind: .movie)
            || app.library.matching(tmdbID: item.tmdbID).contains { $0.match?.mediaType == .movie && app.library.isWatched($0) }
    }

    /// A small glass capsule that opens the card (with a 44 pt touch area).
    private func chip(@ViewBuilder _ label: () -> some View) -> some View {
        Button {
            router.ratingPrompt = RatingPrompt(item: item, editing: true, profile: app.profiles.activeID)
        } label: {
            label()
                .foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .glassCapsule()
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
