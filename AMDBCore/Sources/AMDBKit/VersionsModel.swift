import AMDBCore
import Foundation
import Observation

@Observable @MainActor
public final class VersionsModel {
    public let query: MediaQuery
    /// An episode's season, searched alongside it: a pack is the way to get an episode nobody shares on its own.
    public let seasonQuery: MediaQuery?
    public let playNow: [LibraryEntry]
    public private(set) var snapshot = ReleaseSnapshot()
    public private(set) var seasonSnapshot = ReleaseSnapshot()
    public private(set) var isLoading = false
    /// The resolutions shown; empty = all of them.
    public private(set) var resolutions: Set<Resolution>
    public var sort: ReleaseSort = .seeders

    @ObservationIgnored private let searcher: any ReleaseSearching
    @ObservationIgnored private let completedHashes: Set<String>
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var seasonTask: Task<Void, Never>?
    @ObservationIgnored private var searching = 0

    /// false: no search source is set up, so nothing can be found.
    public let hasSources: Bool
    /// The Smart Get rule `recommended` follows; nil: nothing is recommended.
    @ObservationIgnored private let rule: SmartGetRule?

    public init(query: MediaQuery, searcher: any ReleaseSearching, playNow: [LibraryEntry],
                completedHashes: Set<String>, minimumResolution: Resolution?, hasSources: Bool = true, rule: SmartGetRule? = nil) {
        self.query = query
        self.rule = switch query {
        // Words can find any title, so none of them is "the" one.
        case .text: nil
        case .season: rule.map { SeasonFallback.packRule($0, episodes: nil) }
        case .movie, .episode: rule
        }
        self.hasSources = hasSources
        if case let .episode(imdbID, title, season, _) = query {
            seasonQuery = .season(imdbID: imdbID, title: title, season: season)
        } else {
            seasonQuery = nil
        }
        self.searcher = searcher
        self.playNow = playNow
        self.completedHashes = completedHashes
        resolutions = minimumResolution?.andHigher ?? []
    }

    public var rows: [Release] { snapshot.releases.filtered(resolutions: resolutions).sorted(by: sort) }
    /// The whole season's packs, for an episode.
    public var seasonRows: [Release] { seasonSnapshot.releases.filtered(resolutions: resolutions).sorted(by: sort) }
    public var failures: [ProviderFailure] { snapshot.failures }

    /// The version Get & Watch would take, once every source has answered. None when it's in put.io already.
    public var recommended: Release? {
        guard let rule, !isLoading, let best = SmartPicker.pick(snapshot.releases, rule: rule), !isInPutio(best) else { return nil }
        return best
    }

    /// Something is recommended for this search, now or when it's done.
    public var recommends: Bool { rule != nil }

    /// The other versions by resolution, each group in the chosen order.
    public var groups: [VersionGroup] {
        let best = recommended?.id
        return VersionGroup.groups(rows.filter { $0.id != best })
    }

    /// What to say when nothing was found.
    public var emptyHint: String {
        guard hasSources else { return NoMatchReason.noSourcesMessage }
        let advice = "Try again, turn on more sources in Settings, or use a VPN if some sites are blocked where you are."
        guard query.imdbID == nil, query.title != nil else { return advice }
        return "This title has no IMDb id yet, so sources were searched by name (\u{201C}\(query.searchText)\u{201D}). \(advice)"
    }

    /// "a and b didn't answer." when some sources failed, for screens that don't list each one.
    public var failureSummary: String? {
        let names = failures.map(\.providerID)
        guard !names.isEmpty else { return nil }
        let list = names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        return "\(list) didn't answer."
    }

    public var availableResolutions: [Resolution] {
        Set((snapshot.releases + seasonSnapshot.releases).map(\.parsed.resolution)).filter { $0 != .unknown }.sorted(by: >)
    }

    public func showAll() { resolutions = [] }

    /// Adds or takes away one resolution. Taking away the last one there is anything in shows all again.
    public func toggle(_ resolution: Resolution) {
        if resolutions.contains(resolution) { resolutions.remove(resolution) } else { resolutions.insert(resolution) }
        if resolutions.isDisjoint(with: availableResolutions) { resolutions = [] }
    }

    /// How many versions were found when the picked resolutions hide every one of them (0 when any shows).
    public var hiddenByResolution: Int {
        rows.isEmpty && seasonRows.isEmpty ? snapshot.releases.count + seasonSnapshot.releases.count : 0
    }

    public func isInPutio(_ release: Release) -> Bool {
        release.infoHash.map(completedHashes.contains) ?? false
    }

    public func start() {
        cancel()
        snapshot = ReleaseSnapshot()
        seasonSnapshot = ReleaseSnapshot()
        task = follow(query) { [weak self] in self?.snapshot = $0 }
        if let seasonQuery { seasonTask = follow(seasonQuery) { [weak self] in self?.seasonSnapshot = $0 } }
    }

    public func cancel() {
        task?.cancel()
        seasonTask?.cancel()
        task = nil
        seasonTask = nil
        searching = 0
        isLoading = false
    }

    /// Streams `query` into `update`; loading lasts until every search running is complete.
    private func follow(_ query: MediaQuery, _ update: @escaping (ReleaseSnapshot) -> Void) -> Task<Void, Never> {
        searching += 1
        isLoading = true
        let stream = searcher.stream(for: query)
        return Task {
            var done = false
            for await next in stream {
                // A search started again (or closed) leaves this one's results out.
                guard !Task.isCancelled else { break }
                update(next)
                if next.isComplete, !done { done = true; finishOne() }
            }
            if !done, !Task.isCancelled { finishOne() }
        }
    }

    private func finishOne() {
        searching = max(searching - 1, 0)
        isLoading = searching > 0
    }
}
