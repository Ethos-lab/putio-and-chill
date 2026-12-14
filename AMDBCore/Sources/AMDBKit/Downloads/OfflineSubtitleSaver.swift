import AMDBCore
import Foundation

/// Saves a download's subtitles next to it: for each of the profile's languages, put.io's track when it has one,
/// else the best OpenSubtitles match. Everything is kept in the subtitle cache under the file's `putio-<id>-` names,
/// so deleting the download's subtitles (`SubtitleFileCache.removePutio`) takes all of them, and the offline player
/// lists them with put.io's own (`SubtitleFinder` merges `readSavedExtras`).
@MainActor
public struct OfflineSubtitleSaver {
    public struct Outcome: Sendable, Equatable {
        /// Languages of the profile that still have no subtitle saved.
        public var missing: [String]
        /// OpenSubtitles said today's downloads are used up (during this run).
        public var quotaReached: Bool
        /// Languages (`OfflineSubtitlePlan.key`) OpenSubtitles answered a search for, found or really not found. Only
        /// these count as a try: not a run without service or login, offline, a failed request, or a skipped one.
        public var answered: [String]
    }

    let putio: PutioSubtitleSource?
    let service: (any SubtitleService)?
    let session: @MainActor () async -> OpenSubtitlesLogin?
    let hasher: (@Sendable () async -> String?)?
    let cache: SubtitleFileCache
    let store: LocalStore
    let gate: OpenSubtitlesGate
    /// Whether the download's subtitle is switched on as the profile's pick for the file: only for the profile that
    /// started the download, while it's the app's, and never for the built-in Guest, which keeps no picks; asked when
    /// it's done.
    let remembersChoices: @MainActor () -> Bool

    public init(putio: PutioSubtitleSource?, service: (any SubtitleService)?,
                session: @escaping @MainActor () async -> OpenSubtitlesLogin? = { nil },
                hasher: (@Sendable () async -> String?)? = nil, cache: SubtitleFileCache, store: LocalStore, gate: OpenSubtitlesGate,
                remembersChoices: @escaping @MainActor () -> Bool = { true }) {
        self.putio = putio; self.service = service; self.session = session; self.hasher = hasher
        self.cache = cache; self.store = store; self.gate = gate; self.remembersChoices = remembersChoices
    }

    /// The profile's languages with a subtitle saved for the file (put.io's or OpenSubtitles').
    public static func savedTracks(fileID: Int64, cache: SubtitleFileCache) -> [PutioSubtitle] {
        let listed = (cache.readPutioList(fileID: fileID) ?? []) + cache.readSavedExtras(fileID: fileID)
        return listed.filter { cache.readPutio(fileID: fileID, key: $0.key) != nil }
    }

    /// Languages in `wanted` with nothing saved yet.
    public static func missing(_ wanted: [String], fileID: Int64, cache: SubtitleFileCache) -> [String] {
        let have = Set(savedTracks(fileID: fileID, cache: cache).compactMap { ($0.languageCode ?? $0.language).map(OfflineSubtitlePlan.key) })
        return wanted.filter { !have.contains(OfflineSubtitlePlan.key($0)) }
    }

    /// One run for one download. `mayAskOpenSubtitles` is asked again before every OpenSubtitles call (the quota can
    /// be hit by another download meanwhile), and OpenSubtitles work is one at a time across downloads (`gate`).
    /// `isWanted` is asked before every write: a download removed meanwhile gets nothing saved.
    public func save(_ context: SubtitleContext, languages wanted: [String], mayAskOpenSubtitles: @MainActor () -> Bool,
                     isWanted: @MainActor () -> Bool = { true }, onQuotaReached: @MainActor () -> Void = {}) async -> Outcome {
        let fileID = context.fileID
        var tracks = cache.readPutioList(fileID: fileID) ?? []
        if let putio, let listed = try? await putio.list() {
            tracks = listed
            if isWanted() { cache.writePutioList(listed, fileID: fileID) }
        }
        let saved = Self.savedTracks(fileID: fileID, cache: cache).compactMap { ($0.languageCode ?? $0.language) }
        let plan = OfflineSubtitlePlan.languages(profile: wanted, saved: saved, putioTracks: tracks)
        if let putio {
            for track in plan.fromPutio {
                guard let text = try? await putio.text(track.key), !text.isEmpty, isWanted() else { continue }
                cache.writePutio(text, fileID: fileID, key: track.key)
            }
        }
        var quota = false
        var answered: [String] = []
        // Whatever is still missing: put.io has nothing, or its track came back empty.
        let toFind = Self.missing(wanted, fileID: fileID, cache: cache)
        if let service, !toFind.isEmpty, isWanted() {
            await gate.run {
                var hash: String?
                var hashed = false
                for language in toFind {
                    guard mayAskOpenSubtitles(), isWanted() else { break }
                    if !hashed { hash = await hasher?(); hashed = true }
                    guard let search = await Self.find(language, context: context, hash: hash, service: service) else { continue }
                    answered.append(OfflineSubtitlePlan.key(language))
                    guard let found = search else { continue }
                    do {
                        guard mayAskOpenSubtitles() else { break }
                        guard let text = try await text(of: found, service: service), isWanted() else { continue }
                        let track = PutioSubtitle(key: "ost-\(found.fileID)", language: SubtitleMenu.displayName(found.language),
                                                  languageCode: found.language, name: found.release, source: OfflineSubtitlePlan.savedSource)
                        cache.writePutio(text, fileID: fileID, key: track.key)
                        cache.writeSavedExtras(cache.readSavedExtras(fileID: fileID).filter { $0.key != track.key } + [track], fileID: fileID)
                    } catch OpenSubtitlesError.quotaReached {
                        quota = true
                        onQuotaReached()
                        break
                    } catch {
                        continue
                    }
                }
            }
        }
        if isWanted() { await turnOnDefault(fileID: fileID, wanted: wanted) }
        return Outcome(missing: Self.missing(wanted, fileID: fileID, cache: cache), quotaReached: quota,
                       answered: answered)
    }

    /// nil: OpenSubtitles couldn't be reached. Otherwise its answer: the best result, or `.some(nil)` for none.
    private static func find(_ language: String, context: SubtitleContext, hash: String?,
                             service: any SubtitleService) async -> SubtitleResult?? {
        let code = SubtitleFinder.openSubtitlesCode(language)
        let parsed = ReleaseNameParser.parse(context.fileName)
        let season = context.season ?? parsed.season
        let episode = context.episode ?? parsed.episode
        let byID = SubtitleSearch(tmdbID: context.tmdbID, kind: context.kind ?? (season != nil ? .tv : .movie), season: season,
                                  episode: episode, query: nil, languages: [code], movieHash: hash)
        do {
            var found = context.tmdbID == nil ? [] : try await service.search(byID)
            if found.isEmpty {
                let query = parsed.title.isEmpty ? context.title : parsed.title
                found = try await service.search(SubtitleSearch(tmdbID: nil, kind: nil, season: season, episode: episode, query: query,
                                                                languages: [code], movieHash: hash))
            }
            return .some(OfflineSubtitlePlan.best(found))
        } catch {
            return nil
        }
    }

    /// The text of a result: the copy kept from an earlier pick (no download is spent), else a download.
    private func text(of result: SubtitleResult, service: any SubtitleService) async throws -> String? {
        let text: String
        if let cached = cache.read(result.fileID) {
            text = cached
        } else {
            let download = try await service.download(fileID: result.fileID, login: await session())
            text = try await service.text(at: download.link)
        }
        return SubtitleParser.parse(text).cues.isEmpty ? nil : text
    }

    /// A downloaded video comes with its subtitle switched on: the first of the profile's languages that is saved.
    /// A pick the user already made for this file (including Off) stays. An OpenSubtitles subtitle is kept on this
    /// device only, so it isn't made the profile's pick (every device shares those, and it would show nothing where
    /// it isn't saved): the offline player turns it on anyway, as the preferred language's track.
    private func turnOnDefault(fileID: Int64, wanted: [String]) async {
        guard remembersChoices(), await store.snapshot.subtitleChoices[fileID] == nil else { return }
        let saved = Self.savedTracks(fileID: fileID, cache: cache)
        guard let pick = SubtitleFinder.bestTrack(saved, for: wanted), pick.source != OfflineSubtitlePlan.savedSource else { return }
        let choice = SubtitleFinder.choice(for: pick)
        await store.update { $0.subtitleChoices[fileID] = choice }
    }
}

/// OpenSubtitles work one download at a time, so a quota answer reaches the next download before it asks, and
/// searches and downloads from several finished downloads don't arrive at once.
@MainActor
public final class OpenSubtitlesGate {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init() {}

    func run<T>(_ body: () async -> T) async -> T {
        if busy { await withCheckedContinuation { waiting.append($0) } } else { busy = true }
        let result = await body()
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
        return result
    }
}
