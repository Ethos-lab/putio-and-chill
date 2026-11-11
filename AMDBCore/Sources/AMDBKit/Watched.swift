import Foundation

/// When a video counts as watched: it's then out of Continue Watching (a show's next episode takes its place), put.io's
/// position is reset, and the user's other devices are told.
public enum Watched {
    /// The position from which a video is watched: its last 10%, but at most its last 10 minutes (end credits run
    /// long: a 52-minute episode stopped 3 minutes before the end, when they start, is watched), and never less than
    /// the credits of a very short video.
    ///
    /// A known credits start (from the server, a chapter or learned timing; never the estimate) lowers it when it is
    /// plausible and at 80% of the running time or later, so stopping in a movie's long credits counts as watched. (The
    /// Next Episode card may come from a start at 50%; marking watched, which loses the resume point and tells the
    /// servers, wants a later one.)
    public static func threshold(duration: Double, creditsStart: Double? = nil) -> Double? {
        guard duration.isFinite, duration > 0 else { return nil }
        let usual = duration - max(NextUp.creditsLength(duration: duration), min(duration * 0.1, 600))
        if let creditsStart, creditsStart >= duration * watchedCreditsShare, Credits.isPlausible(creditsStart, duration: duration) {
            return min(usual, creditsStart)
        }
        return usual
    }

    /// The earliest a found credits start counts towards watched, as a share of the running time.
    static let watchedCreditsShare = 0.8

    public static func isReached(position: Double, duration: Double, creditsStart: Double? = nil) -> Bool {
        guard let threshold = threshold(duration: duration, creditsStart: creditsStart) else { return false }
        return position >= threshold
    }

    /// A play shorter than this (opened by mistake, a peek) doesn't un-mark a watched video: it would then be neither
    /// watched nor resumable, and drop out of Continue Watching altogether.
    public static let rewatchSeconds = 30
}
