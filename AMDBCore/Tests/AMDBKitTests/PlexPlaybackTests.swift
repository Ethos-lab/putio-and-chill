import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// Playing a Plex item through the app's player path: what the server hears from a whole playback (`PlaybackSession`
/// driving `PlexSource`), and its subtitles next to OpenSubtitles.
@MainActor @Suite struct PlexPlaybackTests {
    nonisolated private static let auth = PlexAuth(deviceName: "iPad", deviceID: "dev-1", appVersion: "1", platform: "iOS", token: nil)

    private static func source(_ transport: PlexTransport) -> PlexSource {
        var server = plexRecord
        server.connection = plexLocal
        return PlexSource(server: server, makeClient: { PlexServerClient(baseURL: $0, token: "SRVTOKEN", auth: auth, transport: transport) })
    }

    private static func entry(duration: Double = 600) -> LibraryEntry {
        let file = PutioFile(id: SourceID.stable("px:srv-aaa:102"), name: "Sintel 4K.mkv", size: 14625077,
                             videoMetadata: .init(duration: duration))
        return LibraryEntry(file: file, match: nil, folderName: nil,
                            source: .plex(PlexRef(serverID: "srv-aaa", ratingKey: "102",
                                                  partKey: "/library/parts/7002/1760000100/file.mkv", container: "mkv",
                                                  videoCodec: "hevc", audioCodec: "eac3")))
    }

    // MARK: What the server hears

    @Test func aPlaybackSendsPlayingProgressStoppedAndScrobblesOnce() async {
        let transport = plexIdentified { _ in (200, Data()) }
        let px = Self.source(transport)
        let entry = Self.entry()
        let session = PlaybackSession(fileID: entry.id, resumeFrom: 0, source: px, entry: entry, library: nil)
        await session.begin(seconds: 0)
        await session.tick(seconds: 5, duration: 600)     // under 10 s since the last save: nothing
        await session.tick(seconds: 30, duration: 600)
        await session.finish(seconds: 31, duration: 600)  // paused
        await session.resumed(seconds: 31, duration: 600)
        await session.tick(seconds: 580, duration: 600)   // past the watched point
        await session.tick(seconds: 590, duration: 600)
        await session.close(seconds: 595, duration: 600)
        await session.close(seconds: 595, duration: 600)  // once
        await session.tick(seconds: 598, duration: 600)   // after the stop: nothing more goes out
        let requests = transport.calls
        #expect(requests.map { $0.url!.path } == ["/:/timeline", "/:/timeline", "/:/timeline", "/:/timeline", "/:/scrobble", "/:/timeline"])
        let timelines = requests.filter { $0.url!.path == "/:/timeline" }.map { plexQuery($0.url!) }
        #expect(timelines.map { $0["state"] } == ["playing", "playing", "paused", "playing", "stopped"])
        // Milliseconds; stopped at 0 once watched (Plex keeps it watched).
        #expect(timelines.map { $0["time"] } == ["0", "30000", "31000", "31000", "0"])
        #expect(timelines.allSatisfy { $0["ratingKey"] == "102" && $0["duration"] == "600000" })
        // A direct playback: no transcode session, nothing to stop.
        #expect(timelines.allSatisfy { $0["X-Plex-Session-Identifier"] == nil })
        #expect(plexQuery(requests[4].url!)["key"] == "102")
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "X-Plex-Token") == "SRVTOKEN" })
    }

    @Test func anHLSPlaybackTiesItsReportsToTheTranscodeAndStopsIt() async throws {
        let transport = plexIdentified { _ in (200, Data()) }
        let px = Self.source(transport)
        let entry = Self.entry()
        // The player asks for the stream first (the Mac app, or after the original failed), then plays it.
        let hls = try await px.playback(for: entry, prefer: .hls)
        let transcode = try #require(plexQuery(hls.url)["session"])
        let session = PlaybackSession(fileID: entry.id, resumeFrom: 120, source: px, entry: entry, library: nil)
        await session.begin(seconds: 120)
        await session.tick(seconds: 135, duration: 600)
        await session.close(seconds: 140, duration: 600)
        let requests = transport.calls
        #expect(requests.map { $0.url!.path } == ["/:/timeline", "/:/timeline", "/:/timeline", "/video/:/transcode/universal/stop"])
        let timelines = requests.dropLast().map { plexQuery($0.url!) }
        #expect(timelines.map { $0["state"] } == ["playing", "playing", "stopped"])
        #expect(timelines.map { $0["time"] } == ["120000", "135000", "140000"])
        #expect(timelines.allSatisfy { $0["X-Plex-Session-Identifier"] == transcode })
        #expect(plexQuery(requests[3].url!)["session"] == transcode)
        // The next playback is a new one: a new transcode session.
        let next = try await px.playback(for: entry, prefer: .hls)
        #expect(plexQuery(next.url)["session"] != transcode)
    }

    @Test func aFailedOriginalFallsBackToTheTranscodeOnce() async throws {
        let px = Self.source(plexIdentified { _ in (200, Data()) })
        let entry = Self.entry()
        // An MKV with HEVC and E-AC-3: the built-in player on the original; the Mac app gets the transcode.
        let first = SourceRoute.first(applePlays: SourceRoute.applePlays(entry.source), preference: .builtIn, builtInAvailable: true)
        #expect(first == .original(.builtIn))
        #expect(try await px.playback(for: entry, prefer: try #require(first.preference)).kind == .original)
        let retry = SourceRoute.after(failed: first)
        #expect(retry == .hls)
        #expect(try await px.playback(for: entry, prefer: try #require(retry.preference)).kind == .hls)
        #expect(SourceRoute.after(failed: retry) == .fail)
    }

    // MARK: Subtitles

    nonisolated static let englishSRT = "1\r\n00:00:01,000 --> 00:00:03,000\r\n<i>Hello</i> from Plex\r\n\r\n2\r\n00:00:04,000 --> 00:00:05,500\r\nSecond line\r\n"
    nonisolated static let spanishSRT = "\u{FEFF}1\n00:00:01,000 --> 00:00:03,000\nHola desde Plex\n"

    /// The fixtures' server, with the external subtitle files and the original file (range requests answered with zeros).
    nonisolated private static func server(_ request: URLRequest) -> (Int, Data) {
        switch request.url!.path {
        case "/library/streams/12": (200, Data(englishSRT.utf8))
        case "/library/streams/14": (200, Data(spanishSRT.utf8))
        case "/library/parts/7002/1760000100/file.mkv": (206, Data(count: 65536))
        default: plexLibraryResponse(request)
        }
    }

    @Test func plexSRTTracksAreListedWithOpenSubtitles() async throws {
        let transport = PlexTransport { Self.server($0) }
        let px = Self.source(transport)
        let entry = Self.entry()
        // As the app reads a track: the text of the URL the source gives.
        let tracks = PutioSubtitleSource.tracks(of: px, entry: entry) { url in
            String(decoding: try await HTTPRequester(service: "subtitles", transport: transport).data(URLRequest(url: url)), as: UTF8.self)
        }
        let context = SubtitleContext(fileID: entry.id, fileName: entry.file.name, title: "Sintel", tmdbID: 45745,
                                      kind: .movie, season: nil, episode: nil)
        let finder = SubtitleFinder(context: context, service: nil, putio: tracks, store: LocalStore(fileURL: nil),
                                    cache: SubtitleFileCache(directory: nil), language: "es", preferredLanguages: ["es"],
                                    sourceName: "Living Room Server")
        await finder.restore()
        // The external SRT files; the embedded PGS track is the player's.
        #expect(finder.putioTracks.map(\.key) == ["12", "14"])
        #expect(finder.putioTracks.map(\.languageCode) == ["eng", "spa"])
        #expect(finder.putioTracks.allSatisfy { $0.source == "source" })
        #expect(finder.putioTracks[1].name == "Spanish (SRT External) (forced)")
        // The preferred language picks Plex's Spanish track; SRT (a byte-order mark, comma decimals) parses.
        #expect(finder.choice?.putioKey == "14")
        #expect(finder.text(at: 2) == "Hola desde Plex")
        await finder.choose(finder.putioTracks[0])
        #expect(finder.message == nil)
        #expect(finder.text(at: 2) == "Hello from Plex")
        #expect(finder.text(at: 5) == "Second line")
        let fetched = transport.requests.map(\.url!).filter { $0.path.hasPrefix("/library/streams/") }
        #expect(fetched.map(\.path) == ["/library/streams/14", "/library/streams/12"])
        #expect(fetched.allSatisfy { plexQuery($0)["X-Plex-Token"] == "SRVTOKEN" })
    }

    @Test func openSubtitlesHashesThePlexOriginalWithItsSize() async throws {
        let transport = PlexTransport { Self.server($0) }
        let px = Self.source(transport)
        let hash = await PutioSubtitleSource.hasher(of: px, entry: Self.entry(), transport: transport)?()
        #expect(hash?.count == 16)
        let ranges = transport.requests.filter { $0.value(forHTTPHeaderField: "Range") != nil }
        #expect(ranges.map { $0.url!.absoluteString } == Array(repeating:
            "http://192.168.1.20:32400/library/parts/7002/1760000100/file.mkv?X-Plex-Token=SRVTOKEN", count: 2))
        #expect(Set(ranges.compactMap { $0.value(forHTTPHeaderField: "Range") })
            == ["bytes=0-65535", "bytes=\(14625077 - 65536)-\(14625077 - 1)"])
        // Without the size there's no hash (and nothing is fetched for it).
        let sizeless = LibraryEntry(file: PutioFile(id: Self.entry().id, name: "Sintel 4K.mkv"), match: nil, folderName: nil,
                                    source: Self.entry().source)
        #expect(PutioSubtitleSource.hasher(of: px, entry: sizeless, transport: transport) == nil)
    }

    @Test func onlySubtitleFilesTheAppReadsAreListed() async throws {
        let metadata = #"""
        {"MediaContainer":{"Metadata":[{"ratingKey":"102","type":"movie","title":"Sintel","Media":[{"container":"mkv","Part":[{"key":"/library/parts/7002/1760000100/file.mkv","Stream":[
          {"id":21,"streamType":3,"codec":"srt","languageCode":"eng","displayTitle":"English (SRT External)","key":"/library/streams/21"},
          {"id":22,"streamType":3,"codec":"ass","languageCode":"jpn","displayTitle":"Japanese (ASS External)","key":"/library/streams/22"},
          {"id":23,"streamType":3,"codec":"vobsub","languageCode":"fra","displayTitle":"French (VOBSUB External)","key":"/library/streams/23"},
          {"id":24,"streamType":3,"codec":"webvtt","languageCode":"deu","displayTitle":"German (WEBVTT External)","key":"/library/streams/24"},
          {"id":25,"streamType":3,"languageCode":"ita","displayTitle":"Italian (External)","key":"/library/streams/25"},
          {"id":26,"streamType":3,"codec":"subrip","languageCode":"spa","displayTitle":"Spanish (External)","key":"/library/streams/26"}]}]}]}]}}
        """#
        let px = Self.source(plexIdentified { request in
            request.url!.path == "/library/metadata/102" ? (200, Data(metadata.utf8)) : (404, Data())
        })
        let subs = try await px.subtitles(for: Self.entry())
        // ASS and image subtitles don't parse as text cues: left to the player (SRT, WebVTT and unknown are kept).
        #expect(subs.map(\.id) == ["21", "24", "25", "26"])
    }
}
