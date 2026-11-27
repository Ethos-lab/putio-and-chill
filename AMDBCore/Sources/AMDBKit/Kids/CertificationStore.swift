import AMDBCore
import Foundation
import Observation

/// A movie or show by its TMDB id: what a rating belongs to.
public struct TitleRef: Hashable, Sendable, Codable {
    public let tmdbID: Int
    public let kind: MediaKind

    public init(tmdbID: Int, kind: MediaKind) { self.tmdbID = tmdbID; self.kind = kind }

    /// Nil for a person.
    public init?(_ item: CatalogItem) {
        guard item.mediaType != .person else { return nil }
        self.init(tmdbID: item.tmdbID, kind: item.mediaType)
    }

    /// A library file's title; an episode is its show. Nil when the file isn't matched.
    public init?(_ match: LibraryMatch?) {
        guard let match, match.mediaType != .person else { return nil }
        self.init(tmdbID: match.tmdbID, kind: match.mediaType)
    }

    /// "movie-603", as `CatalogItem.id`.
    public var key: String { "\(kind.rawValue)-\(tmdbID)" }
}

/// Age ratings of titles, looked up once each from TMDB and kept on the device (30 days; no rating, 7 days), at most
/// four lookups at a time. Lists filter with `answer(for:)`, which also reads `version`, so a list that showed a title
/// as unknown draws again when its rating lands.
@Observable @MainActor
public final class CertificationStore {
    public enum Answer: Sendable, Equatable { case known(AgeRating?), unknown }

    public struct Entry: Codable, Sendable, Equatable {
        public var rating: AgeRating?
        public var at: Date
    }

    public static let knownFor: TimeInterval = 30 * 86_400
    public static let unknownFor: TimeInterval = 7 * 86_400
    public static let retryAfter: TimeInterval = 60
    public static let maxLookups = 4

    /// Bumped each time an answer lands.
    public private(set) var version = 0

    @ObservationIgnored private var entries: [String: Entry]
    @ObservationIgnored private var queue: [TitleRef] = []
    /// Queued or being looked up.
    @ObservationIgnored private var pending: Set<String> = []
    @ObservationIgnored private var running = 0
    @ObservationIgnored private var failedAt: [String: Date] = [:]
    @ObservationIgnored private var waiters: [String: [UUID: CheckedContinuation<Void, Never>]] = [:]
    @ObservationIgnored private var lookup: (@Sendable (TitleRef) async throws -> AgeRating?)?
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let sleep: @Sendable (TimeInterval) async -> Void
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// Lookups started (tests).
    @ObservationIgnored private(set) var lookups = 0

    public init(fileURL: URL?, now: @escaping () -> Date = Date.init,
                sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.fileURL = fileURL
        self.now = now
        self.sleep = sleep
        entries = fileURL.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    public static func defaultURL() -> URL { StorageLocation.directory.appending(path: "certifications.json") }

    /// The lookup to use (TMDB), or nil without one (nothing is looked up; unknown stays unknown).
    public func configure(lookup: (@Sendable (TitleRef) async throws -> AgeRating?)?) {
        self.lookup = lookup
        if lookup == nil {
            queue.removeAll()
            pending.removeAll()
            let all = waiters.values.flatMap(\.values)
            waiters.removeAll()
            for waiter in all { waiter.resume() }
        }
        startLookups()
    }

    /// What's known of `ref`'s rating. An unknown or stale one is queued for a lookup (a stale one is still returned).
    public func answer(for ref: TitleRef) -> Answer {
        _ = version
        guard let entry = entries[ref.key] else {
            request(ref)
            return .unknown
        }
        if !isFresh(entry) { request(ref) }
        return .known(entry.rating)
    }

    /// A rating learned elsewhere (a title page's details).
    public func note(_ rating: AgeRating?, for ref: TitleRef) {
        let entry = Entry(rating: rating, at: now())
        guard entries[ref.key]?.rating != rating || !(entries[ref.key].map(isFresh) ?? false) else { return }
        entries[ref.key] = entry
        version += 1
        scheduleSave()
    }

    /// Waits until each title with no answer yet has one, or its lookup failed.
    public func ensure(_ refs: [TitleRef]) async {
        let missing = refs.filter { entries[$0.key] == nil }
        guard lookup != nil, !missing.isEmpty else { return }
        for ref in missing { request(ref, force: true) }
        for ref in missing where entries[ref.key] == nil && pending.contains(ref.key) {
            if Task.isCancelled { return }
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if Task.isCancelled { continuation.resume() } else { waiters[ref.key, default: [:]][id] = continuation }
                }
            } onCancel: {
                Task { @MainActor [weak self] in self?.cancelWaiter(id, key: ref.key) }
            }
        }
    }

    private func cancelWaiter(_ id: UUID, key: String) {
        waiters[key]?.removeValue(forKey: id)?.resume()
        if waiters[key]?.isEmpty == true { waiters[key] = nil }
    }

    // MARK: Lookups

    private func isFresh(_ entry: Entry) -> Bool {
        now().timeIntervalSince(entry.at) < (entry.rating == nil ? Self.unknownFor : Self.knownFor)
    }

    private func request(_ ref: TitleRef, force: Bool = false) {
        let key = ref.key
        guard lookup != nil, !pending.contains(key) else { return }
        if !force, let failed = failedAt[key], now().timeIntervalSince(failed) < Self.retryAfter { return }
        pending.insert(key)
        queue.append(ref)
        startLookups()
    }

    private func startLookups() {
        while running < Self.maxLookups, !queue.isEmpty, let lookup {
            let ref = queue.removeFirst()
            running += 1
            lookups += 1
            Task { [weak self] in
                let result: Result<AgeRating?, any Error>
                do { result = .success(try await lookup(ref)) } catch { result = .failure(error) }
                self?.finish(ref, result)
            }
        }
    }

    private func finish(_ ref: TitleRef, _ result: Result<AgeRating?, any Error>) {
        running -= 1
        pending.remove(ref.key)
        switch result {
        case let .success(rating):
            entries[ref.key] = Entry(rating: rating, at: now())
            failedAt[ref.key] = nil
            version += 1
            scheduleSave()
        case .failure:
            failedAt[ref.key] = now()
            // Views that drew the title as unknown ask again once the retry time has passed.
            let sleep = sleep
            Task { [weak self] in
                await sleep(Self.retryAfter)
                self?.version += 1
            }
        }
        for waiter in (waiters.removeValue(forKey: ref.key) ?? [:]).values { waiter.resume() }
        startLookups()
    }

    // MARK: File

    private func scheduleSave() {
        guard fileURL != nil, saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.flush()
        }
    }

    /// Writes the file now.
    func flush() {
        saving?.cancel()
        saving = nil
        guard let fileURL, let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Tests: until nothing is queued or running.
    func idle() async {
        while running > 0 || !queue.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
    }
}
