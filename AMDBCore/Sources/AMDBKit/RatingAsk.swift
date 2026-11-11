import AMDBCore
import Foundation

/// When the player's close asks "How was it?" (`AppModel.shouldAskToRate` decides the rest: the setting, a rating
/// already given, asked before), and about which title.
public enum RatingAsk {
    /// Whether this play took the title to its watched point (`Watched`): the session saved it watched
    /// (`PlaybackSession.reachedWatched`: also after seeking back, and when the next episode was asked for), or it
    /// closes past that point. A title watched before that this play opened past the point (its credits, say) and
    /// closed again doesn't count; one watched again from before the point does.
    public static func reachedWatched(sessionSawWatched: Bool, position: Double, duration: Double, creditsStart: Double?,
                                      startedAt: Double, watchedBefore: Bool) -> Bool {
        let threshold = Watched.threshold(duration: duration, creditsStart: creditsStart)
        let reached = sessionSawWatched || threshold.map { position.isFinite && position >= $0 } == true
        guard reached, watchedBefore else { return reached }
        guard let threshold else { return false }
        return startedAt < threshold
    }

    /// As a player closes: what to ask about now, and what to hold for the player starting next. `finished`: the title
    /// this play reached watched (nil if it didn't); `held`: one finished by the player before (autoplay). While the
    /// next episode starts nothing is asked: the newest finished title is held. Otherwise the close asks once, about
    /// the last title finished.
    public static func onClose<Title>(finished: Title?, held: Title?, nextStarting: Bool) -> (ask: Title?, hold: Title?) {
        nextStarting ? (nil, finished ?? held) : (finished ?? held, nil)
    }

    /// Whether the card can show now. While something else is presented over the app (Settings, Versions, Fix Match,
    /// Add Source) a second sheet wouldn't show, and while a player is open it would be out of place: the card waits.
    public static func canShowNow(somethingPresented: Bool, playerOpen: Bool) -> Bool {
        !somethingPresented && !playerOpen
    }

    /// A card asked for one profile (nil: signed out) shows to, and saves for, only that profile.
    public static func isStillFor(askedFor: String?, active: String?) -> Bool { askedFor == active }

    /// What the card names: the movie, or "Severance · S2 E4 · Episode name" (the name left out until it's known).
    public static func titleLine(title: String, season: Int?, episode: Int?, episodeName: String?) -> String {
        guard let season, let episode else { return title }
        let name = episodeName?.isEmpty == false ? episodeName : nil
        return [title, "S\(season) E\(episode)", name].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A title finished by a player that closed because the next episode was starting (autoplay, Next Episode, a version of
/// it), held for that next player's close (`RatingAsk.onClose`).
public struct RatingHold<Title> {
    /// Held longer than this when a player starts, or when the next one doesn't start after all: stale (a resume
    /// prompt may sit for a while before it's answered).
    public static var maxAge: TimeInterval { 1800 }

    private var held: (title: Title, show: Int?, at: Date)?

    public init() {}

    public var isEmpty: Bool { held == nil }

    /// Holds the newest title finished (`show`: its show's TMDB id).
    public mutating func hold(_ title: Title, show: Int?, at date: Date) { held = (title, show, date) }

    /// A player starts on `startingShow`: it takes the held title only when it plays the same show and the title was
    /// held moments ago. Anything else lets it go: asking over the new video would interrupt it, and asking at that
    /// unrelated player's close would be out of context.
    public mutating func take(startingShow: Int?, at date: Date) -> Title? {
        defer { held = nil }
        guard let held, let show = held.show, show == startingShow, date.timeIntervalSince(held.at) < Self.maxAge else { return nil }
        return held.title
    }

    /// The next player doesn't start after all (its resume prompt cancelled, its versions closed, its stream not
    /// found): the held title, to ask about now. One held longer than `maxAge` is let go unasked (a resume prompt
    /// left up for hours: asking then would be out of context).
    public mutating func release(at date: Date = Date()) -> Title? {
        defer { held = nil }
        guard let held, date.timeIntervalSince(held.at) < Self.maxAge else { return nil }
        return held.title
    }

    /// Lets the held title go unasked (the profile is switching).
    public mutating func drop() { held = nil }
}

