import AMDBCore
import Foundation
import Network
import Testing
@testable import AMDBKit

@MainActor
@Suite(.serialized)
struct TVLinkTests {
    private func wait(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition(), "\(what)")
    }

    private func started(_ server: TVLinkServer) async throws -> TVLinkClient.FoundTV {
        server.start(advertise: false)
        try await wait("listening") { server.port.map { $0.rawValue != 0 } ?? false }
        return TVLinkClient.FoundTV(id: server.id, name: "Living Room", endpoint: .hostPort(host: "127.0.0.1", port: try #require(server.port)))
    }

    private let playing = TVNowPlaying(playID: "p1", title: "Severance", episodeLabel: "Season 2 · Episode 4", kind: .tv, tmdbID: 95396,
                                       season: 2, episode: 4, position: 100, duration: 3000, isPlaying: true)

    @Test func pairsWithTheSameCodeThenFollowsAndControls() async throws {
        let tvTokens = InMemoryTokenStore(), phoneTokens = InMemoryTokenStore()
        let server = TVLinkServer(tokens: tvTokens, name: "Living Room")
        let client = TVLinkClient(tokens: phoneTokens, name: "Phone\n1")
        defer { client.stop(); server.stop() }
        let tv = try await started(server)
        server.isPairing = true
        client.pair(with: tv)
        try await wait("the TV asks") { server.request != nil }
        try await wait("the phone's code") { if case .code = client.pairing { true } else { false } }
        #expect(client.pairing == .code(try #require(server.request).code, tv: "Living Room"))
        #expect(server.request?.name == "Phone 1")
        #expect(server.request?.code.count == 4)
        #expect(client.tvs.isEmpty, "nothing is paired before Allow")

        server.allow()
        try await wait("paired") { client.pairing == .done("Living Room") }
        #expect(server.phones.map(\.name) == ["Phone 1"])

        var commands: [PhoneMessage] = []
        server.onCommand = { commands.append($0) }
        client.see([tv])
        try await wait("connected") { client.connectedTV != nil && !server.connected.isEmpty }
        server.send(.state(playing))
        let track = SubtitleTrack(cues: [SubtitleCue(start: 10, end: 12, text: "One"), SubtitleCue(start: 20, end: 22, text: "Two")])
        server.send(.script(TVScript(playID: "p1", track: track, offset: 1.5)))
        try await wait("state and script") { client.nowPlaying != nil && client.script != nil }
        #expect(client.nowPlaying == playing)
        #expect(client.script?.lines.map(\.start) == [11.5, 21.5])
        client.send(.seek(seconds: 21.5))
        client.send(.playPause)
        try await wait("commands") { commands.count == 2 }
        #expect(commands == [.seek(seconds: 21.5), .playPause])
        #expect(client.nowPlaying?.isPlaying == false)

        // Known again after a relaunch of both.
        #expect(TVLinkServer(tokens: tvTokens, name: "x").phones == server.phones)
        #expect(TVLinkClient(tokens: phoneTokens, name: "x").tvs == client.tvs)

        server.remove(server.phones[0])
        try await wait("dropped") { client.connectedTV == nil && client.nowPlaying == nil }
    }

    @Test func aBigScriptArrivesWhole() async throws {
        let server = TVLinkServer(tokens: InMemoryTokenStore(), name: "TV"), client = TVLinkClient(tokens: InMemoryTokenStore(), name: "P")
        defer { client.stop(); server.stop() }
        let tv = try await started(server)
        server.isPairing = true
        client.pair(with: tv)
        try await wait("asks") { server.request != nil }
        server.allow()
        try await wait("paired") { !client.tvs.isEmpty }
        client.see([tv])
        try await wait("connected") { client.connectedTV != nil }
        let cues = (0..<6000).map { SubtitleCue(start: Double($0), end: Double($0) + 1, text: "Line \($0) " + String(repeating: "x", count: 80)) }
        server.send(.state(playing))
        server.send(.script(TVScript(playID: "p1", track: SubtitleTrack(cues: cues), offset: 0)))
        try await wait("script") { client.script?.lines.count == 6000 }
    }

    @Test func pairingOnlyWhileThePageIsOpenAndDenyMeansNo() async throws {
        let server = TVLinkServer(tokens: InMemoryTokenStore(), name: "TV"), client = TVLinkClient(tokens: InMemoryTokenStore(), name: "P")
        defer { client.stop(); server.stop() }
        let tv = try await started(server)
        client.pair(with: tv)
        try await wait("refused") { if case .failed = client.pairing { true } else { false } }
        #expect(server.request == nil)
        server.isPairing = true
        client.pair(with: tv)
        try await wait("asks") { server.request != nil }
        server.isPairing = false
        try await wait("denied") { client.pairing == .failed("The TV didn't allow it.") }
        #expect(server.phones.isEmpty && client.tvs.isEmpty && server.request == nil)
    }

    @Test func anUnknownPhoneOrAWrongKeyGetsNothing() async throws {
        let server = TVLinkServer(tokens: InMemoryTokenStore(), name: "TV")
        defer { server.stop() }
        let tv = try await started(server)
        // Paired as far as this phone thinks, with a key the TV doesn't have.
        let tokens = InMemoryTokenStore()
        LinkPeerStore(tokens: tokens, account: "tvlink.tvs").save([LinkPeer(id: server.id, name: "TV", key: Data(count: 32))])
        let client = TVLinkClient(tokens: tokens, name: "P")
        defer { client.stop() }
        client.see([tv])
        try await Task.sleep(for: .milliseconds(300))
        #expect(client.connectedTV == nil && server.connected.isEmpty)

        // The TV knows this phone's id, but with another key: nothing it sends can be read, and it obeys nothing.
        let known = InMemoryTokenStore()
        LinkPeerStore(tokens: known, account: "tvlink.phones").save([LinkPeer(id: client.id, name: "P", key: Data(repeating: 1, count: 32))])
        let other = TVLinkServer(tokens: known, name: "TV2")
        defer { other.stop() }
        let tv2 = try await started(other)
        LinkPeerStore(tokens: tokens, account: "tvlink.tvs").save([LinkPeer(id: other.id, name: "TV2", key: Data(count: 32))])
        let second = TVLinkClient(tokens: tokens, name: "P")
        defer { second.stop() }
        var obeyed = 0
        other.onCommand = { _ in obeyed += 1 }
        other.onConnected = { other.send(.state(playing)) }
        second.see([tv2])
        try await Task.sleep(for: .milliseconds(300))
        second.send(.playPause)
        try await Task.sleep(for: .milliseconds(200))
        #expect(second.nowPlaying == nil && obeyed == 0)
    }

    @Test func aSwappedKeyIsCaughtByTheCommitment() throws {
        let tv = LinkPairing.Half(), attacker = LinkPairing.Half()
        #expect(LinkPairing.commitment(publicKey: attacker.publicKey, nonce: attacker.nonce) != tv.commitment)
        // Someone in between makes two exchanges: the two screens show different codes.
        let phone = LinkPairing.Half()
        func code(_ mine: LinkPairing.Half, _ theirs: LinkPairing.Half, tv: LinkPairing.Half, phone: LinkPairing.Half) throws -> Data {
            try LinkPairing.finish(mine, theirs: theirs.publicKey, exchange: .init(
                tvID: "t", phoneID: "p", tvKey: tv.publicKey, tvNonce: tv.nonce, phoneKey: phone.publicKey, phoneNonce: phone.nonce)).key
        }
        #expect(try code(tv, phone, tv: tv, phone: phone) == code(phone, tv, tv: tv, phone: phone))
        #expect(try code(tv, attacker, tv: tv, phone: attacker) != code(phone, attacker, tv: attacker, phone: phone))
    }

    @Test func messagesCannotBeRepeatedOrChanged() throws {
        let key = LinkPairing.random(32), a = LinkPairing.random(16), b = LinkPairing.random(16)
        var tv = LinkChannel(key: key, phoneNonce: a, tvNonce: b, role: .tv)
        var phone = LinkChannel(key: key, phoneNonce: a, tvNonce: b, role: .phone)
        let first = try tv.seal(Data("one".utf8))
        #expect(try phone.open(first) == Data("one".utf8))
        #expect(throws: (any Error).self) { try phone.open(first) }
        var changed = try tv.seal(Data("two".utf8))
        changed[0] ^= 1
        #expect(throws: (any Error).self) { try phone.open(changed) }
        #expect(throws: (any Error).self) { try tv.open(first) }
    }

    @Test func positionRunsOnWhilePlaying() {
        #expect(playing.position(after: 5) == 105)
        var paused = playing; paused.isPlaying = false
        #expect(paused.position(after: 5) == 100)
        #expect(playing.position(after: 9999) == 3000)
        var later = playing; later.position = 105.4
        #expect(!later.changed(from: playing, after: 5))
        later.position = 140
        #expect(later.changed(from: playing, after: 5))
        #expect(paused.changed(from: playing, after: 0))
    }

    @Test func theLineBeingSaid() {
        let script = TVScript(playID: "p", track: SubtitleTrack(cues: [SubtitleCue(start: 10, end: 12, text: "A"), SubtitleCue(start: 20, end: 22, text: "B")]), offset: 0)
        #expect(script.line(at: 5) == nil)
        #expect(script.line(at: 11)?.text == "A")
        #expect(script.line(at: 15)?.text == "A")
        #expect(script.line(at: 20)?.text == "B")
    }
}
