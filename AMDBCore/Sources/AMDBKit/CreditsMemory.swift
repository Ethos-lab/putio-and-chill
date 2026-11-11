import Foundation

/// Learns, per show, how long before the end the credits start, from where the viewer skipped or watched them.
/// Kept on this device (not per profile). Reads are immediate; writes go to the store in order, in the background.
@MainActor
public final class CreditsMemory {
    static let keep = 6
    static let minimumLength = 10.0
    static let maximumLength = 480.0
    static let maximumShare = 0.15

    private let store: LocalStore
    private var samples: [Int: [Double]]
    private var lastWrite: Task<Void, Never>?

    public init(store: LocalStore) {
        self.store = store
        samples = store.initialCreditsSamples
    }

    /// The median of the last samples for the show, once there are at least two.
    public func learnedLength(showTMDBID: Int) -> Double? {
        guard let list = samples[showTMDBID], list.count >= 2 else { return nil }
        let sorted = list.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    /// Notes that the credits started at `position` of `duration`; ignored unless that is 10 s to
    /// min(15% of the running time, 480 s) before the end.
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
