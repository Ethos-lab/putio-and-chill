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
}
