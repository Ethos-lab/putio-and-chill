import AMDBCore
import AMDBKit
import SwiftUI

/// What "How was it?" asks about on Apple TV: a movie, or one episode of a show (`TitleMarks.key`).
struct TVRatingPrompt: Identifiable, Equatable {
    /// `TitleMarks.key`: `m:<tmdb>` or `e:<tmdb>:<season>:<episode>`.
    let key: String
    /// The movie, or the episode's show.
    let item: CatalogItem
    let season: Int?
    let episode: Int?
    /// The profile it's asked for (`Profiles.activeID`; nil signed out): shown to, and saved for, only that one.
    let profile: String?

    var id: String { key }

    /// The movie, or an episode of a show; nil for anything without a title key (a file that isn't matched).
    init?(item: CatalogItem, season: Int?, episode: Int?, profile: String?) {
        let isShow = item.mediaType == .tv
        guard let key = TitleMarks.key(tmdbID: item.tmdbID, kind: item.mediaType, season: isShow ? season : nil,
                                       episode: isShow ? episode : nil) else { return nil }
        self.key = key
        self.item = item
        self.season = isShow ? season : nil
        self.episode = isShow ? episode : nil
        self.profile = profile
    }
}

/// "How was it?" after watching, full screen: the title, ten numbers in a row with focus starting on 7, and Not now.
/// Selecting a number saves it at once and closes; Menu is Not now. No IMDb button: the TV has no browser.
struct TVRatingCard: View {
    let prompt: TVRatingPrompt
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Int?
    @State private var episodeName: String?
    @State private var started = false
    @State private var shownAt: Date?

    /// Where focus starts: a fair "good", one step either way to say more.
    private static let firstFocus = 7
    private static let notNowID = 0

    var body: some View {
        ZStack {
            TVBackdrop(path: prompt.item.backdropPath ?? prompt.item.posterPath, seed: prompt.item.title)
            Color.black.opacity(0.62).ignoresSafeArea()
            VStack(spacing: 0) {
                Text(RatingAsk.titleLine(title: prompt.item.title, season: prompt.season, episode: prompt.episode,
                                         episodeName: episodeName))
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(TVMetrics.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(maxWidth: 1300)
                Text("How was it?")
                    .font(.system(size: 76, weight: .bold))
                    .padding(.top, 14)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 26) {
                    ForEach(TitleRatings.values, id: \.self) { value in choice(value) }
                }
                .padding(.top, 70)
                .focusSection()
                HStack {
                    Button("Not now") { if takesInput { dismiss() } }
                        .tvPill()
                        .focused($focused, equals: Self.notNowID)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 70)
                .focusSection()
                Text("You can turn this off in Settings.")
                    .font(.system(size: 25))
                    .foregroundStyle(TVMetrics.secondaryText)
                    .padding(.top, 44)
            }
            .padding(.horizontal, 80)
            .defaultFocus($focused, Self.firstFocus)
        }
        .onAppear {
            guard !started else { return }
            started = true
            // Another profile was picked since it was asked: not this one's to answer.
            guard isForActiveProfile else {
                dismiss()
                return
            }
            focused = Self.firstFocus
            shownAt = Date()
            // Shown: this TV won't ask this profile about it again.
            app.markAsked(key: prompt.key)
        }
        .onExitCommand { if takesInput { dismiss() } }
        .task { await loadEpisodeName() }
        // The profile changed under the card: it goes, saving nothing.
        .onChange(of: app.profiles.activeID) { _, _ in if !isForActiveProfile { dismiss() } }
    }

    /// A press that was on its way as the card came up (a second Menu leaving the player, a stray click) isn't an
    /// answer: the card takes input a moment after it shows.
    private var takesInput: Bool { shownAt.map { Date().timeIntervalSince($0) >= Self.inputDelay } ?? false }
    private static let inputDelay: TimeInterval = 0.7

    private var isForActiveProfile: Bool { RatingAsk.isStillFor(askedFor: prompt.profile, active: app.profiles.activeID) }

    /// One number: a glass circle with a star, white when focused; the stars up to the focused one fill.
    private func choice(_ value: Int) -> some View {
        Button {
            guard takesInput else { return }
            if isForActiveProfile { app.rate(key: prompt.key, value: value) }
            dismiss()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: (focused.map { $0 >= value && $0 != Self.notNowID } ?? false) ? "star.fill" : "star")
                    .font(.system(size: 22, weight: .bold))
                Text("\(value)").font(.system(size: 38, weight: .bold).monospacedDigit())
            }
        }
        .buttonStyle(TVRatingChoiceStyle())
        .focused($focused, equals: value)
        .accessibilityLabel("Rate \(value) out of 10")
    }

    /// The episode's name, when the season is known to the catalog.
    private func loadEpisodeName() async {
        guard let season = prompt.season, let episode = prompt.episode, let catalog = app.catalog else { return }
        let episodes = (try? await catalog.season(tvID: prompt.item.tmdbID, number: season)) ?? []
        episodeName = episodes.first { $0.number == episode }?.name
    }
}

/// A round number on the rating card: frosted glass at rest, solid white with black text when focused, as the TV's
/// other buttons.
private struct TVRatingChoiceStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ChoiceBody(configuration: configuration)
    }

    private struct ChoiceBody: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.isFocused) private var focused

        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Color.black : .white)
                .frame(width: 112, height: 112)
                .background {
                    if focused {
                        Circle().fill(.white)
                    } else {
                        Circle().fill(.ultraThinMaterial)
                            .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 1))
                    }
                }
                .scaleEffect(configuration.isPressed ? 0.95 : (focused ? 1.14 : 1))
                .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 20, y: 12)
                .animation(.easeOut(duration: 0.16), value: focused)
        }
    }
}
