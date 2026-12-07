import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// The server's own credits marker: Plex's `Marker` list and Jellyfin's Outro media segment, through
/// `MediaSource.creditsStart(for:)`.
@Suite struct CreditsMarkerTests {
    private static let auth = PlexAuth(deviceName: "iPad", deviceID: "dev-1", appVersion: "1", platform: "iOS", token: nil)

    private static func plex(_ markers: String) -> (PlexSource, PlexTransport) {
        let body = #"{"MediaContainer":{"Metadata":[{"ratingKey":"102","type":"movie","title":"Sintel","Marker":[\#(markers)]}]}}"#
        let transport = plexIdentified { request in
            request.url!.path == "/library/metadata/102" ? (200, Data(body.utf8)) : (404, Data())
        }
        var server = plexRecord
        server.connection = plexLocal
        let source = PlexSource(server: server, makeClient: {
            PlexServerClient(baseURL: $0, token: "SRVTOKEN", auth: auth, transport: transport)
        })
        return (source, transport)
    }

    private static func plexEntry() -> LibraryEntry {
        let file = PutioFile(id: SourceID.stable("px:srv-aaa:102"), name: "Sintel.mkv", size: 1)
        return LibraryEntry(file: file, match: nil, folderName: nil,
                            source: .plex(PlexRef(serverID: "srv-aaa", ratingKey: "102", partKey: nil, container: "mkv",
                                                  videoCodec: nil, audioCodec: nil)))
    }

    @Test func plexPrefersTheFinalCreditsMarker() async {
        let (px, transport) = Self.plex("""
        {"type":"credits","startTimeOffset":2580000,"endTimeOffset":2700000,"final":true},
        {"type":"credits","startTimeOffset":2640000,"endTimeOffset":2700000}
        """)
        #expect(await px.creditsStart(for: Self.plexEntry()) == 2580)
        let call = transport.calls.first { $0.url!.path == "/library/metadata/102" }
        #expect(plexQuery(call!.url!)["includeMarkers"] == "1")
    }

    @Test func plexFinalMayBeAStringOrANumber() async {
        let (px, _) = Self.plex("""
        {"type":"credits","startTimeOffset":2580000,"final":"1"},
        {"type":"credits","startTimeOffset":2640000,"final":0}
        """)
        #expect(await px.creditsStart(for: Self.plexEntry()) == 2580)
    }

    @Test func plexWithoutAFinalTakesTheLaterCredits() async {
        let (px, _) = Self.plex("""
        {"type":"credits","startTimeOffset":2640000},
        {"type":"credits","startTimeOffset":2580000}
        """)
        #expect(await px.creditsStart(for: Self.plexEntry()) == 2640)
    }

    @Test func plexIntroOnlyIsNil() async {
        let (px, _) = Self.plex(#"{"type":"intro","startTimeOffset":10000,"endTimeOffset":70000}"#)
        #expect(await px.creditsStart(for: Self.plexEntry()) == nil)
    }

    // MARK: Jellyfin

    private final class Transport: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [URLRequest] = []
        private let handler: @Sendable (URLRequest) throws -> (Int, Data)
        init(_ handler: @escaping @Sendable (URLRequest) throws -> (Int, Data)) { self.handler = handler }
        var requests: [URLRequest] { lock.withLock { recorded } }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            lock.withLock { recorded.append(request) }
            let (status, data) = try handler(request)
            return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        func retire() {}
    }

    private static func jellyfin(_ transport: Transport) -> JellyfinSource {
        let server = JellyfinServer(serverID: "SERVERID", name: "Home", address: URL(string: "http://jf.local:8096")!,
                                    userID: "USERID", userName: "me")
        let auth = JellyfinAuth(deviceName: "iPad", deviceID: "d", appVersion: "1", token: "TOK")
        return JellyfinSource(server: server, client: JellyfinClient(baseURL: server.address, auth: auth, transport: transport))
    }

    private static func jfEntry() -> LibraryEntry {
        let file = PutioFile(id: SourceID.stable("jf:SERVERID:ITEM"), name: "x.mkv", size: 1)
        return LibraryEntry(file: file, match: nil, folderName: nil,
                            source: .jellyfin(JellyfinRef(serverID: "SERVERID", itemID: "ITEM", mediaSourceID: "MS")))
    }

    @Test func jellyfinOutroStartsInSeconds() async {
        let body = #"{"Items":[{"Id":"a","ItemId":"ITEM","Type":"Outro","StartTicks":24000000000,"EndTicks":26000000000}],"TotalRecordCount":1}"#
        let transport = Transport { _ in (200, Data(body.utf8)) }
        #expect(await Self.jellyfin(transport).creditsStart(for: Self.jfEntry()) == 2400)
        let request = transport.requests[0]
        #expect(request.url!.path == "/MediaSegments/ITEM")
        #expect(request.url!.query?.contains("includeSegmentTypes=Outro") == true)
    }

    @Test func jellyfinTakesTheLatestOutro() async {
        let body = #"{"Items":[{"Type":"Outro","StartTicks":24000000000},{"Type":"Outro","StartTicks":25000000000}]}"#
        #expect(await Self.jellyfin(Transport { _ in (200, Data(body.utf8)) }).creditsStart(for: Self.jfEntry()) == 2500)
    }

    /// Only these are asked (and the Next Episode offer held for them); put.io, WebDAV and folders never are.
    @Test func onlyPlexAndJellyfinCanHaveAMarker() {
        #expect(Self.plex("").0.canHaveCreditsMarker)
        #expect(Self.jellyfin(Transport { _ in (404, Data()) }).canHaveCreditsMarker)
        #expect(!FakeSource().canHaveCreditsMarker)
    }

    @Test func jellyfinOlderServerIsNil() async {
        #expect(await Self.jellyfin(Transport { _ in (404, Data()) }).creditsStart(for: Self.jfEntry()) == nil)
    }

    @Test func jellyfinNetworkErrorIsNil() async {
        let source = Self.jellyfin(Transport { _ in throw URLError(.notConnectedToInternet) })
        #expect(await source.creditsStart(for: Self.jfEntry()) == nil)
    }

    // MARK: Intro markers

    @Test func plexIntroMarkerInSeconds() async {
        let (px, transport) = Self.plex("""
        {"type":"intro","startTimeOffset":12000,"endTimeOffset":72500},
        {"type":"credits","startTimeOffset":2580000,"endTimeOffset":2700000}
        """)
        #expect(await px.introRange(for: Self.plexEntry()) == 12...72.5)
        let call = transport.calls.first { $0.url!.path == "/library/metadata/102" }
        #expect(plexQuery(call!.url!)["includeMarkers"] == "1")
    }

    @Test func plexIntroWithoutAnEndIsNil() async {
        let (px, _) = Self.plex(#"{"type":"intro","startTimeOffset":12000}"#)
        #expect(await px.introRange(for: Self.plexEntry()) == nil)
        let (credits, _) = Self.plex(#"{"type":"credits","startTimeOffset":2580000,"endTimeOffset":2700000}"#)
        #expect(await credits.introRange(for: Self.plexEntry()) == nil)
    }

    @Test func jellyfinIntroSegmentInSeconds() async {
        let body = #"{"Items":[{"Type":"Intro","StartTicks":100000000,"EndTicks":700000000}],"TotalRecordCount":1}"#
        let transport = Transport { _ in (200, Data(body.utf8)) }
        #expect(await Self.jellyfin(transport).introRange(for: Self.jfEntry()) == 10...70)
        let request = transport.requests[0]
        #expect(request.url!.path == "/MediaSegments/ITEM")
        #expect(request.url!.query?.contains("includeSegmentTypes=Intro") == true)
    }

    @Test func jellyfinIntroWithoutAnEndIsNil() async {
        let body = #"{"Items":[{"Type":"Intro","StartTicks":100000000},{"Type":"Outro","StartTicks":24000000000,"EndTicks":26000000000}]}"#
        #expect(await Self.jellyfin(Transport { _ in (200, Data(body.utf8)) }).introRange(for: Self.jfEntry()) == nil)
        #expect(await Self.jellyfin(Transport { _ in (404, Data()) }).introRange(for: Self.jfEntry()) == nil)
    }

    @Test func sourcesWithoutMarkersHaveNoIntro() async {
        let file = PutioFile(id: 1, name: "x.mkv", size: 1)
        let entry = LibraryEntry(file: file, match: nil, folderName: nil, source: nil)
        #expect(await PutioSource(putio: FakePutio()).introRange(for: entry) == nil)
    }

    @Test func sourcesWithoutMarkersAnswerNil() async {
        let file = PutioFile(id: 1, name: "x.mkv", size: 1)
        let entry = LibraryEntry(file: file, match: nil, folderName: nil, source: nil)
        #expect(await PutioSource(putio: FakePutio()).creditsStart(for: entry) == nil)
        let address = URL(string: "http://nas.local")!
        let dav = WebDAVSource(server: WebDAVServer(name: "NAS", address: address),
                               client: WebDAVClient(baseURL: address, credentials: nil, transport: Transport { _ in (404, Data()) }))
        #expect(await dav.creditsStart(for: entry) == nil)
    }
}
