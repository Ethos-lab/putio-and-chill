import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// Playing a video from a source other than put.io (a Jellyfin server): which player and stream, what the source
/// hears while it plays, and its subtitles.
@MainActor @Suite struct SourcePlaybackTests {
    // MARK: Which player

    struct Case: Sendable, CustomTestStringConvertible {
        let container: String?, video: String?, audio: String?
        let applePlays: Bool
        var testDescription: String { "\(container ?? "nil") \(video ?? "nil") \(audio ?? "nil")" }
    }

    nonisolated static let cases: [Case] = [
        Case(container: "mp4", video: "h264", audio: "aac", applePlays: true),
        Case(container: "mov", video: "h264", audio: "aac", applePlays: true),
        Case(container: "m4v", video: "hevc", audio: "eac3", applePlays: true),
        Case(container: "MP4", video: "H264", audio: "AC3", applePlays: true),
        // ffprobe's format list for any ISO media file
        Case(container: "mov,mp4,m4a,3gp,3g2,mj2", video: "hevc", audio: "alac", applePlays: true),
        Case(container: "mov,mp4,m4a,3gp,3g2,mj2", video: "h264", audio: nil, applePlays: true),
        Case(container: "mp4", video: "h264", audio: "mp3", applePlays: true),
        Case(container: "mp4", video: "h264", audio: "flac", applePlays: true),
        Case(container: "mkv", video: "h264", audio: "aac", applePlays: false),
        Case(container: "webm", video: "vp9", audio: "opus", applePlays: false),
        Case(container: "avi", video: "mpeg4", audio: "mp3", applePlays: false),
        Case(container: "mp4", video: "h264", audio: "dts", applePlays: false),
        Case(container: "mp4", video: "h264", audio: "truehd", applePlays: false),
        Case(container: "mp4", video: "mpeg4", audio: "aac", applePlays: false),
        Case(container: "mp4", video: "av1", audio: "aac", applePlays: false),
        // Unknown video: the built-in player is the safer guess.
        Case(container: "mp4", video: nil, audio: "aac", applePlays: false),
        Case(container: nil, video: "h264", audio: "aac", applePlays: false),
        Case(container: nil, video: nil, audio: nil, applePlays: false),
    ]

    @Test(arguments: cases) func applesPlayerPlaysOnlyMP4WithItsCodecs(_ c: Case) {
        #expect(SourceRoute.applePlays(container: c.container, videoCodec: c.video, audioCodec: c.audio) == c.applePlays)
        let ref = EntrySource.jellyfin(JellyfinRef(serverID: "s", itemID: "i", container: c.container, videoCodec: c.video,
                                                   audioCodec: c.audio))
        #expect(ref.mediaInfo == SourceMediaInfo(container: c.container, videoCodec: c.video, audioCodec: c.audio))
        #expect(SourceRoute.applePlays(ref) == c.applePlays)
        // iPhone, iPad, Apple TV: Apple's player on the original, else the built-in one on the original.
        #expect(SourceRoute.first(applePlays: SourceRoute.applePlays(ref), preference: .builtIn, builtInAvailable: true)
            == (c.applePlays ? .original(.apple) : .original(.builtIn)))
        // The Mac app (no built-in player): the server's transcode instead.
        #expect(SourceRoute.first(applePlays: SourceRoute.applePlays(ref), preference: .builtIn, builtInAvailable: false)
            == (c.applePlays ? .original(.apple) : .hls))
    }

    /// What Plex reports in `Media` (container, `videoCodec`, `audioCodec`): DTS is "dca", Dolby TrueHD "truehd".
    nonisolated static let plexCases: [Case] = [
        Case(container: "mp4", video: "h264", audio: "aac", applePlays: true),
        Case(container: "mov", video: "h264", audio: "aac", applePlays: true),
        Case(container: "m4v", video: "h264", audio: "ac3", applePlays: true),
        Case(container: "mp4", video: "hevc", audio: "eac3", applePlays: true),
        Case(container: "mp4", video: "hevc", audio: "ac3", applePlays: true),
        Case(container: "mp4", video: "h264", audio: "mp3", applePlays: true),
        Case(container: "mp4", video: "h264", audio: "alac", applePlays: true),
        Case(container: "mp4", video: "h264", audio: "flac", applePlays: true),
        Case(container: "mp4", video: "h264", audio: nil, applePlays: true),
        Case(container: "mkv", video: "h264", audio: "aac", applePlays: false),
        Case(container: "mkv", video: "hevc", audio: "eac3", applePlays: false),
        Case(container: "mkv", video: "hevc", audio: "truehd", applePlays: false),
        Case(container: "mkv", video: "h264", audio: "dca", applePlays: false),
        Case(container: "mp4", video: "h264", audio: "dca", applePlays: false),
        Case(container: "mp4", video: "hevc", audio: "truehd", applePlays: false),
        Case(container: "mp4", video: "h264", audio: "opus", applePlays: false),
        Case(container: "mp4", video: "mpeg4", audio: "aac", applePlays: false),
        Case(container: "mp4", video: "vc1", audio: "ac3", applePlays: false),
        Case(container: "mp4", video: "mpeg2video", audio: "ac3", applePlays: false),
        Case(container: "mp4", video: "av1", audio: "aac", applePlays: false),
        Case(container: "avi", video: "mpeg4", audio: "mp3", applePlays: false),
        Case(container: "webm", video: "vp9", audio: "opus", applePlays: false),
        Case(container: "ts", video: "h264", audio: "aac", applePlays: false),
        Case(container: "mp4", video: nil, audio: "aac", applePlays: false),
        Case(container: nil, video: nil, audio: nil, applePlays: false),
    ]

    @Test(arguments: plexCases) func plexItemsRouteByTheSameTable(_ c: Case) {
        let ref = EntrySource.plex(PlexRef(serverID: "s", ratingKey: "1", partKey: "/library/parts/1/2/file",
                                           container: c.container, videoCodec: c.video, audioCodec: c.audio))
        #expect(ref.mediaInfo == SourceMediaInfo(container: c.container, videoCodec: c.video, audioCodec: c.audio))
        #expect(SourceRoute.applePlays(ref) == c.applePlays)
        #expect(SourceRoute.first(applePlays: SourceRoute.applePlays(ref), preference: .builtIn, builtInAvailable: true)
            == (c.applePlays ? .original(.apple) : .original(.builtIn)))
        // The Mac app: Plex's transcode for anything Apple's player can't play as it is.
        #expect(SourceRoute.first(applePlays: SourceRoute.applePlays(ref), preference: .builtIn, builtInAvailable: false)
            == (c.applePlays ? .original(.apple) : .hls))
        #expect(SourceRoute.first(applePlays: SourceRoute.applePlays(ref), preference: .convert, builtInAvailable: true)
            == (c.applePlays ? .original(.apple) : .hls))
    }

    @Test func putioEntriesHaveNoSourceRoute() {
        #expect(SourceRoute.applePlays(nil) == false)
    }

    @Test func convertPreferenceUsesTheTranscode() {
        #expect(SourceRoute.first(applePlays: false, preference: .convert, builtInAvailable: true) == .hls)
        #expect(SourceRoute.first(applePlays: true, preference: .convert, builtInAvailable: true) == .original(.apple))
    }

    @Test func aFailedOriginalRetriesOnceAsTheTranscode() {
        #expect(SourceRoute.after(failed: .original(.apple)) == .hls)
        #expect(SourceRoute.after(failed: .original(.builtIn)) == .hls)
        #expect(SourceRoute.after(failed: .hls) == .fail)
        #expect(SourceStep.original(.builtIn).preference == .original)
        #expect(SourceStep.hls.preference == .hls)
        #expect(SourceStep.hls.engine == .apple)
        #expect(SourceStep.fail.preference == nil)
    }

    /// Sources without codec info (WebDAV, folders) and their plain files: by extension, never a transcode.
    struct FileCase: Sendable, CustomTestStringConvertible {
        let name: String
        let builtInAvailable: Bool
        let preference: UnsupportedVideoPlayer
        let first: SourceStep
        /// What follows each failure from `first` on.
        let then: [SourceStep]
        var testDescription: String { "\(name) builtIn:\(builtInAvailable) \(preference)" }
    }

    nonisolated static let fileCases: [FileCase] = [
        // iPhone, iPad, Apple TV: MP4/M4V/MOV try Apple's player first, then the built-in one.
        FileCase(name: "a.mp4", builtInAvailable: true, preference: .builtIn, first: .original(.apple), then: [.original(.builtIn), .fail]),
        FileCase(name: "a.M4V", builtInAvailable: true, preference: .builtIn, first: .original(.apple), then: [.original(.builtIn), .fail]),
        FileCase(name: "a.mov", builtInAvailable: true, preference: .convert, first: .original(.apple), then: [.original(.builtIn), .fail]),
        // Anything else goes straight to the built-in player (converting isn't possible, whatever Settings says).
        FileCase(name: "a.mkv", builtInAvailable: true, preference: .builtIn, first: .original(.builtIn), then: [.fail]),
        FileCase(name: "a.avi", builtInAvailable: true, preference: .convert, first: .original(.builtIn), then: [.fail]),
        FileCase(name: "a.webm", builtInAvailable: true, preference: .builtIn, first: .original(.builtIn), then: [.fail]),
        FileCase(name: "noext", builtInAvailable: true, preference: .builtIn, first: .original(.builtIn), then: [.fail]),
        // The Mac (no built-in player): Apple's player for MP4/M4V/MOV, nothing for the rest; never a `.hls` retry.
        FileCase(name: "a.mp4", builtInAvailable: false, preference: .builtIn, first: .original(.apple), then: [.fail]),
        FileCase(name: "a.mov", builtInAvailable: false, preference: .convert, first: .original(.apple), then: [.fail]),
        FileCase(name: "a.mkv", builtInAvailable: false, preference: .builtIn, first: .fail, then: []),
        FileCase(name: "a.ts", builtInAvailable: false, preference: .convert, first: .fail, then: []),
    ]

    @Test(arguments: fileCases) func plainFilesRouteByExtension(_ c: FileCase) {
        for source in [EntrySource.webdav(WebDAVRef(sourceID: "D1", path: "/x/" + c.name, size: nil)),
                       .folder(FolderRef(sourceID: "F1", relativePath: "x/" + c.name, size: nil))] {
            var step = SourceRoute.first(applePlays: SourceRoute.applePlays(source), canTranscode: false, preference: c.preference,
                                         builtInAvailable: c.builtInAvailable)
            #expect(step == c.first)
            var steps: [SourceStep] = []
            while step != .fail {
                step = SourceRoute.after(failed: step, canTranscode: false, builtInAvailable: c.builtInAvailable)
                steps.append(step)
            }
            #expect(steps == c.then)
            #expect(!steps.contains(.hls))
        }
    }

    @Test func whatEachSourceCanDo() {
        #expect(!WebDAVSource(server: WebDAVServer(name: "NAS", address: URL(string: "http://nas.local")!),
                              client: WebDAVClient(baseURL: URL(string: "http://nas.local")!, credentials: nil, transport: RangeTransport()))
            .canTranscode)
        #expect(!FolderSource(id: "F1", name: "Movies", access: FakeFolderAccess()) { _ in URL(filePath: "/tmp") }.canTranscode)
        #expect(JellyfinSource(server: JellyfinServer(serverID: "S", name: "J", address: URL(string: "http://jf.local")!, userID: "U",
                                                      userName: "me"),
                               client: JellyfinClient(baseURL: URL(string: "http://jf.local")!,
                                                      auth: JellyfinAuth(deviceName: "n", deviceID: "d", appVersion: "1", token: "t"),
                                                      transport: RangeTransport()))
            .canTranscode)
        #expect(PutioSource(putio: FakePutio()).canTranscode)
        #expect(FakeSource().canTranscode)
        var plexServer = plexRecord
        plexServer.connection = plexLocal
        let plexAuth = PlexAuth(deviceName: "n", deviceID: "d", appVersion: "1", platform: "iOS", token: nil)
        #expect(PlexSource(server: plexServer, makeClient: { PlexServerClient(baseURL: $0, token: "t", auth: plexAuth, transport: RangeTransport()) })
            .canTranscode)
    }

    /// Apple's player on iOS/tvOS opens URLs in the system's media process, which doesn't read the app's credential
    /// storage (a 401 on the iPhone simulator): a signed-in server's mp4 goes to the built-in player first.
    @Test func aSignInSendsApplesFilesToTheBuiltInPlayer() {
        let ref = EntrySource.webdav(WebDAVRef(sourceID: "D", path: "/a.mp4", size: 1))
        #expect(SourceRoute.first(applePlays: SourceRoute.applePlays(ref), canTranscode: false, preference: .builtIn,
                                  builtInAvailable: true, appleNeedsCredentials: true) == .original(.builtIn))
        // The Mac app has no built-in player: Apple's player is all there is.
        #expect(SourceRoute.first(applePlays: SourceRoute.applePlays(ref), canTranscode: false, preference: .builtIn,
                                  builtInAvailable: false, appleNeedsCredentials: true) == .original(.apple))
        #expect(SourceRoute.first(applePlays: SourceRoute.applePlays(ref), canTranscode: false, preference: .builtIn,
                                  builtInAvailable: true) == .original(.apple))
        let address = URL(string: "http://nas.local")!
        let open = WebDAVSource(server: WebDAVServer(name: "NAS", address: address),
                                client: WebDAVClient(baseURL: address, credentials: nil, transport: RangeTransport()))
        let locked = WebDAVSource(server: WebDAVServer(name: "NAS", address: address, username: "me"),
                                  client: WebDAVClient(baseURL: address, credentials: WebDAVCredentials(username: "me", password: "x"),
                                                       transport: RangeTransport()))
        #expect(!open.applePlayerNeedsCredentials)
        #expect(locked.applePlayerNeedsCredentials)
        #expect(!FakeSource().applePlayerNeedsCredentials)
    }

    @Test func sourcesThatTranscodeRouteAsBefore() {
        // Jellyfin / Plex: a failed original goes to the transcode, whatever player failed.
        #expect(SourceRoute.after(failed: .original(.apple), canTranscode: true, builtInAvailable: true) == .hls)
        #expect(SourceRoute.after(failed: .original(.builtIn), canTranscode: true, builtInAvailable: false) == .hls)
        #expect(SourceRoute.first(applePlays: false, canTranscode: true, preference: .builtIn, builtInAvailable: false) == .hls)
    }

    @Test func theMessageWhenNothingPlays() {
        #expect(SourceRoute.failureMessage(canTranscode: false, builtInAvailable: false)
            == "This video can't play on the Mac. Try it on iPhone, iPad or Apple TV.")
        // A container Apple's player plays failing on the Mac isn't a format problem.
        #expect(SourceRoute.failureMessage(canTranscode: false, builtInAvailable: false, formatIsApples: true)
            == "This video couldn't be played. Check that its server or folder is reachable.")
        #expect(SourceRoute.failureMessage(canTranscode: false, builtInAvailable: true) == "This video couldn't be played.")
        #expect(SourceRoute.failureMessage(canTranscode: true, builtInAvailable: false) == "This video couldn't be played. Try again in a moment.")
    }

    // MARK: What the source hears

    @Test func reportsStartProgressPausesAndStop() async {
        let source = FakeSource()
        let item = FakeSource.item("bbb", name: "Big Buck Bunny.mp4")
        let session = PlaybackSession(fileID: item.entry.id, resumeFrom: 100, source: source, entry: item.entry, library: nil)
        await session.begin(seconds: 100)
        await session.tick(seconds: 105, duration: 600)   // under 10 s since the last save: nothing
        await session.tick(seconds: 110, duration: 600)
        await session.finish(seconds: 112, duration: 600) // paused
        await session.resumed(seconds: 112, duration: 600)
        await session.tick(seconds: 122, duration: 600)
        await session.close(seconds: 125, duration: 600)
        await session.close(seconds: 125, duration: 600)  // once
        await session.tick(seconds: 140, duration: 600)   // after the stop: nothing more goes out
        #expect(source.reports.map(\.event) == [
            .started(seconds: 100), .progress(seconds: 110, paused: false), .progress(seconds: 112, paused: true),
            .progress(seconds: 112, paused: false), .progress(seconds: 122, paused: false), .stopped(seconds: 125),
        ])
        #expect(source.reports.allSatisfy { $0.id == item.entry.id })
    }

    @Test func aTickInFlightWhenPlaybackStopsSendsNoProgressAfterStopped() async {
        let source = FakeSource()
        let item = FakeSource.item("bbb", name: "Big Buck Bunny.mp4")
        let (gate, open) = AsyncStream<Void>.makeStream()
        source.holdStarted = { for await _ in gate { return } }
        let session = PlaybackSession(fileID: item.entry.id, resumeFrom: 0, source: source, entry: item.entry, library: nil)
        // The first tick tells "started" and waits for the slow server; the player closes meanwhile.
        let tick = Task { await session.tick(seconds: 20, duration: 600) }
        while source.reports.isEmpty { await Task.yield() }
        await session.close(seconds: 21, duration: 600)
        open.yield()
        await tick.value
        #expect(source.reports.map(\.event) == [.started(seconds: 0), .stopped(seconds: 21)])
    }

    @Test func watchedIsReportedOnceThenStoppedWithoutAPosition() async {
        let source = FakeSource()
        let item = FakeSource.item("bbb", name: "Big Buck Bunny.mp4")
        let session = PlaybackSession(fileID: item.entry.id, resumeFrom: 0, source: source, entry: item.entry, library: nil)
        await session.begin(seconds: 0)
        await session.tick(seconds: 580, duration: 600)
        await session.tick(seconds: 590, duration: 600)
        await session.close(seconds: 595, duration: 600)
        #expect(source.reports.map(\.event) == [.started(seconds: 0), .played, .stopped(seconds: 0)])
    }

    @Test func startedGoesFirstEvenWithoutBegin() async {
        let source = FakeSource()
        let item = FakeSource.item("bbb", name: "Big Buck Bunny.mp4")
        let session = PlaybackSession(fileID: item.entry.id, resumeFrom: 40, source: source, entry: item.entry, library: nil)
        await session.finish(seconds: 45, duration: 600)
        await session.begin(seconds: 45)
        #expect(source.reports.map(\.event) == [.started(seconds: 40), .progress(seconds: 45, paused: true)])
    }

    @Test func rewatchingForAFewSecondsKeepsItWatchedAtTheSource() async {
        let source = FakeSource(items: [FakeSource.item("bbb", name: "Big Buck Bunny.mp4")])
        let index = LibraryIndex(store: LocalStore(fileURL: nil))
        index.configure(sources: [source], putio: nil, catalog: nil)
        await index.refresh()
        let entry = index.entries[0]
        index.noteProgress(fileID: entry.id, seconds: 0, now: Date(), watched: true)
        #expect(index.isWatched(fileID: entry.id))
        let session = PlaybackSession(fileID: entry.id, resumeFrom: 0, source: source, entry: entry, library: index)
        await session.begin(seconds: 0)
        await session.tick(seconds: 12, duration: 600)
        await session.close(seconds: 15, duration: 600)
        #expect(source.reports.map(\.event) == [.started(seconds: 0), .stopped(seconds: 0)])
        #expect(index.isWatched(fileID: entry.id))
    }

    @Test func putioSessionsSendNothingNew() async {
        let putio = FakePutio()
        let session = PlaybackSession(fileID: 5, resumeFrom: 0, putio: putio, library: nil, retryDelay: .zero)
        await session.begin(seconds: 0)
        await session.resumed(seconds: 50, duration: 600)
        #expect(putio.startFromSets.isEmpty)
        await session.close(seconds: 60, duration: 600)
        #expect(putio.startFromSets.map(\.seconds) == [60])
    }

    @Test func theLibraryFindsAnEntrysSource() async {
        let putio = FakePutio()
        putio.add(PutioFile(id: 10, name: "Dune.mkv", fileType: "VIDEO"), to: 0)
        let source = FakeSource(items: [FakeSource.item("bbb", name: "Big Buck Bunny.mp4")])
        let index = LibraryIndex(store: LocalStore(fileURL: nil))
        index.configure(sources: [PutioSource(putio: putio), source], putio: putio, catalog: nil)
        await index.refresh()
        let jellyfin = index.entries.first { !$0.isPutio }!
        #expect(index.source(for: jellyfin)?.key == source.key)
        #expect(index.source(for: index.entries.first { $0.isPutio }!)?.key == .putio)
        let other = FakeSource.item("x", name: "X.mkv", serverID: "elsewhere").entry
        #expect(index.source(for: other) == nil)
    }

    // MARK: Subtitles

    static let tracks = [
        SourceSubtitle(id: "2", language: "eng", title: "English", url: URL(string: "https://jf.test/2.vtt")!),
        SourceSubtitle(id: "3", language: "fre", title: "Français", url: URL(string: "https://jf.test/3.vtt")!,
                       isForced: true),
    ]

    @Test func sourceTracksAreListedWithOpenSubtitles() async {
        let source = FakeSource()
        source.subtitleTracks = Self.tracks
        let entry = FakeSource.item("sintel", name: "Sintel.mkv").entry
        let fetched = Fetched()
        let tracks = PutioSubtitleSource.tracks(of: source, entry: entry) { url in
            fetched.add(url)
            return "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nHello from \(url.lastPathComponent)\n"
        }
        let context = SubtitleContext(fileID: entry.id, fileName: entry.file.name, title: "Sintel", tmdbID: 45745,
                                      kind: .movie, season: nil, episode: nil)
        let finder = SubtitleFinder(context: context, service: nil, putio: tracks, store: LocalStore(fileURL: nil),
                                    cache: SubtitleFileCache(directory: nil), language: "fr", preferredLanguages: ["fr"],
                                    sourceName: "Home server")
        await finder.restore()
        #expect(finder.sourceName == "Home server")
        #expect(finder.putioTracks.map(\.key) == ["2", "3"])
        #expect(finder.putioTracks.map(\.languageCode) == ["eng", "fre"])
        #expect(finder.putioTracks.allSatisfy { $0.source == "source" })
        #expect(finder.putioTracks[1].name == "Français (forced)")
        // The preferred language picks the server's French track.
        #expect(finder.choice?.putioKey == "3")
        #expect(finder.text(at: 2) == "Hello from 3.vtt")
        #expect(fetched.urls.map(\.lastPathComponent) == ["3.vtt"])
        await finder.choose(finder.putioTracks[0])
        #expect(finder.text(at: 2) == "Hello from 2.vtt")
    }

    @Test func theOriginalFileIsHashedOnlyWithItsSize() async {
        let source = FakeSource()
        let withSize = FakeSource.item("sintel", name: "Sintel.mkv").entry
        #expect(PutioSubtitleSource.hasher(of: source, entry: withSize, transport: RangeTransport()) != nil)
        let sizeless = LibraryEntry(file: PutioFile(id: withSize.id, name: "Sintel.mkv", fileType: "VIDEO"), match: nil,
                                    folderName: nil, source: withSize.source)
        #expect(PutioSubtitleSource.hasher(of: source, entry: sizeless, transport: RangeTransport()) == nil)
        // Two ranges of the original file (64 KiB each) make the hash.
        let transport = RangeTransport()
        let hash = await PutioSubtitleSource.hasher(of: source, entry: withSize, transport: transport)?()
        #expect(hash?.count == 16)
        #expect(transport.urls.allSatisfy { $0 == URL(string: "https://fake.test/\(withSize.id)")! })
        #expect(transport.urls.count == 2)
    }

    @Test func appModelUsesTheEntrysSourceForSubtitles() async {
        let app = AppModel(tokens: InMemoryTokenStore([:]), defaults: testDefaults(), store: LocalStore(fileURL: nil),
                           factory: ServiceFactory(makePutio: { _ in FakePutio() }, makeCatalog: { _ in FakeCatalog() }, makeProvider: { _ in nil }))
        let source = FakeSource(items: [FakeSource.item("sintel", name: "Sintel.mkv")])
        source.subtitleTracks = Self.tracks
        app.library.configure(sources: [source], putio: nil, catalog: nil)
        await app.library.refresh()
        let entry = app.library.entries[0]
        let context = SubtitleContext(fileID: entry.id, fileName: entry.file.name, title: "Sintel", tmdbID: nil, kind: nil,
                                      season: nil, episode: nil)
        let finder = app.subtitleFinder(for: context, fileSize: entry.file.size, entry: entry)
        await finder.restore()
        #expect(finder.sourceName == "Fake server")
        #expect(finder.putioTracks.map(\.key) == ["2", "3"])
        // put.io's own finder is unchanged: no entry, put.io's name.
        #expect(app.subtitleFinder(for: context, fileSize: nil).sourceName == "put.io")
    }
}

private final class Fetched: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL] = []
    var urls: [URL] { lock.withLock { stored } }
    func add(_ url: URL) { lock.withLock { stored.append(url) } }
}

/// Answers range requests with zeros (the hash only needs 64 KiB from each end).
/// Answers every request with 64 KiB (a range of a file), keeping the requests.
final class RangeTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URLRequest] = []
    var requests: [URLRequest] { lock.withLock { stored } }
    var urls: [URL] { requests.map { $0.url! } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { stored.append(request) }
        let response = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: nil, headerFields: nil)!
        return (Data(count: 65536), response)
    }
}
