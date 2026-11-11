import Foundation

/// Learns, per show, how long before the end the credits start, from where the viewer skipped or watched them.
/// Kept on this device (not per profile). Reads are immediate; writes go to the store in order, in the background.
@MainActor
public final class CreditsMemory {
    static let keep = 6
    static let minimumLength = 10.0
    /// A stop further from the end than this is the viewer leaving early, not the credits starting: learning it would
    /// bring the card (and autoplay's skip) minutes early.
    static let maximumLength = 150.0
    static let maximumShare = 0.05

    private let store: LocalStore
    private var samples: [Int: [Double]]
    private var lastWrite: Task<Void, Never>?

    public init(store: LocalStore) {
        self.store = store
        // An older build kept samples from a wider window (up to 8 minutes): those are passed over.
        samples = store.initialCreditsSamples.mapValues { $0.filter(Self.isKeptLength) }.filter { !$0.value.isEmpty }
    }

    private static func isKeptLength(_ length: Double) -> Bool {
        length.isFinite && length >= minimumLength && length <= maximumLength
    }

    /// The median of the last samples for the show, once there are at least two; nil over 3 minutes.
    public func learnedLength(showTMDBID: Int) -> Double? {
        guard let list = samples[showTMDBID], list.count >= 2 else { return nil }
        let sorted = list.sorted()
        let mid = sorted.count / 2
        let median = sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
        return median <= Credits.maximumLearned ? median : nil
    }

    /// Notes that the credits started at `position` of `duration`; ignored unless that is 10 s to
    /// min(5% of the running time, 150 s) before the end.
    public func record(showTMDBID: Int, position: Double, duration: Double) {
        guard duration.isFinite, position.isFinite, duration > 0 else { return }
        let length = duration - position
        guard length >= Self.minimumLength, length <= min(duration * Self.maximumShare, Self.maximumLength) else { return }
        samples[showTMDBID] = Array(((samples[showTMDBID] ?? []) + [length]).suffix(Self.keep))
        let snapshot = samples
        let previous = lastWrite
        lastWrite = Task { [store] in
            await previous?.value
            await store.update { $0.creditsSamples = snapshot }
        }
    }

    /// Waits for pending writes to reach the store.
    public func flush() async { await lastWrite?.value }
}

/// What one play teaches about where a show's credits start. Both players ask this when Next Episode is pressed and
/// when the player closes.
public enum CreditsLearning {
    /// A close this soon after the credits were expected came because the card appeared, not because the credits did.
    static let closeAfterCardGrace = 15.0
    /// Playback has to move this far from where the play started for a close to mean anything.
    static let minimumPlayed = 5.0

    /// The position to record as "credits start here", or nil when this play teaches nothing:
    /// - only episodes teach, and never after Watch Credits;
    /// - nothing is learned when the server or the chapters already said (or nothing is known);
    /// - a resume-and-close (within 5 s of where the play started) records nothing;
    /// - Next pressed while the card was already showing records nothing;
    /// - closing at most 15 s after the card appeared records nothing, so the estimate or the learned start isn't fed
    ///   back to itself.
    /// `CreditsMemory.record` still keeps only stops close to the end.
    public static func sample(position: Double, duration: Double, playStartedAt: Double, credits: CreditsStart?,
                              pressedNext: Bool, choseWatchCredits: Bool, isEpisode: Bool) -> Double? {
        guard isEpisode, !choseWatchCredits, let credits, position.isFinite,
              credits.source == .learned || credits.source == .estimate,
              position > playStartedAt + minimumPlayed else { return nil }
        if pressedNext {
            guard position < credits.seconds else { return nil }
        } else if position >= credits.seconds, position - credits.seconds < closeAfterCardGrace {
            return nil
        }
        return position
    }
}
