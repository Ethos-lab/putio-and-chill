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
    }

    let putio: PutioSubtitleSource?
    let service: (any SubtitleService)?
    let session: @MainActor () async -> OpenSubtitlesLogin?
    let hasher: (@Sendable () async -> String?)?
    let cache: SubtitleFileCache
    let store: LocalStore

    public init(putio: PutioSubtitleSource?, service: (any SubtitleService)?,
                session: @escaping @MainActor () async -> OpenSubtitlesLogin? = { nil },
                hasher: (@Sendable () async -> String?)? = nil, cache: SubtitleFileCache, store: LocalStore) {
        self.putio = putio; self.service = service; self.session = session; self.hasher = hasher
        self.cache = cache; self.store = store
    }

    /// The profile's languages with a subtitle saved for the file (put.io's or OpenSubtitles').
    public static func savedTracks(fileID: Int64, cache: SubtitleFileCache) -> [PutioSubtitle] {
        let listed = (cache.readPutioList(fileID: fileID) ?? []) + cache.readSavedExtras(fileID: fileID)
        return listed.filter { cache.readPutio(fileID: fileID, key: $0.key) != nil }
    }

    /// Languages in `wanted` with nothing saved yet.
    public static func missing(_ wanted: [String], fileID: Int64, cache: SubtitleFileCache) -> [String] {
        let have = Set(savedTracks(fileID: fileID, cache: cache).compactMap { track in
            (track.languageCode ?? track.language).map(LanguageMatcher.code).map(LanguageMatcher.normalize)
        })
        return wanted.filter { !have.contains(LanguageMatcher.normalize($0)) }
    }

    /// One run for one download. `askOpenSubtitles` false: put.io's tracks only (OpenSubtitles said today's
    /// downloads are used up).
    public func save(_ context: SubtitleContext, languages wanted: [String], askOpenSubtitles: Bool,
                     onQuotaReached: @MainActor () -> Void = {}) async -> Outcome {
        let fileID = context.fileID
        var tracks = cache.readPutioList(fileID: fileID) ?? []
        if let putio, let listed = try? await putio.list() {
            tracks = listed
            cache.writePutioList(listed, fileID: fileID)
        }
        let saved = Self.savedTracks(fileID: fileID, cache: cache).compactMap { ($0.languageCode ?? $0.language).map(LanguageMatcher.code) }
        let plan = OfflineSubtitlePlan.languages(profile: wanted, saved: saved, putioTracks: tracks)
        if let putio {
            for track in plan.fromPutio {
                guard let text = try? await putio.text(track.key), !text.isEmpty else { continue }
                cache.writePutio(text, fileID: fileID, key: track.key)
            }
        }
        var quota = false
        if askOpenSubtitles, let service {
            var hash: String?
            var hashed = false
            for language in Self.stillMissing(plan.fromOpenSubtitles, fileID: fileID, cache: cache) {
                if !hashed { hash = await hasher?(); hashed = true }
                guard let found = await Self.find(language, context: context, hash: hash, service: service) else { continue }
                do {
                    guard let text = try await text(of: found, service: service) else { continue }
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
        await turnOnDefault(fileID: fileID, wanted: wanted)
        return Outcome(missing: Self.missing(wanted, fileID: fileID, cache: cache), quotaReached: quota)
    }

    private static func stillMissing(_ languages: [String], fileID: Int64, cache: SubtitleFileCache) -> [String] {
        let missing = Set(missing(languages, fileID: fileID, cache: cache))
        return languages.filter { missing.contains($0) }
    }

    private static func find(_ language: String, context: SubtitleContext, hash: String?, service: any SubtitleService) async -> SubtitleResult? {
        let code = SubtitleFinder.openSubtitlesCode(language)
        let parsed = ReleaseNameParser.parse(context.fileName)
        let season = context.season ?? parsed.season
        let episode = context.episode ?? parsed.episode
        let byID = SubtitleSearch(tmdbID: context.tmdbID, kind: context.kind ?? (season != nil ? .tv : .movie), season: season,
                                  episode: episode, query: nil, languages: [code], movieHash: hash)
        var found = context.tmdbID == nil ? [] : ((try? await service.search(byID)) ?? [])
        if found.isEmpty {
            let query = parsed.title.isEmpty ? context.title : parsed.title
            found = (try? await service.search(SubtitleSearch(tmdbID: nil, kind: nil, season: season, episode: episode, query: query,
                                                              languages: [code], movieHash: hash))) ?? []
        }
        return OfflineSubtitlePlan.best(found)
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
    /// A pick the user already made for this file (including Off) stays.
    private func turnOnDefault(fileID: Int64, wanted: [String]) async {
        guard await store.snapshot.subtitleChoices[fileID] == nil else { return }
        let saved = Self.savedTracks(fileID: fileID, cache: cache)
        guard let pick = SubtitleFinder.bestTrack(saved, for: wanted) else { return }
        let choice = SubtitleFinder.choice(for: pick)
        await store.update { $0.subtitleChoices[fileID] = choice }
    }
}
