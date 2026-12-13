import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

@Suite struct DownloadKeyTests {
    private func entry(id: Int64, match: LibraryMatch?) -> LibraryEntry {
        let file = try! JSONDecoder().decode(PutioFile.self, from: Data("""
        {"id":\(id),"name":"a.mkv","size":1,"file_type":"VIDEO","parent_id":0}
        """.utf8))
        return LibraryEntry(file: file, match: match, folderName: nil)
    }

    @Test func movieKeyIgnoresTheFile() {
        let m = LibraryMatch(tmdbID: 7, mediaType: .movie, season: nil, episode: nil, confidence: 1)
        #expect(DownloadKey.of(entry(id: 1, match: m)) == DownloadKey.of(entry(id: 2, match: m)))
        #expect(DownloadKey.of(entry(id: 1, match: m)) == .movie(tmdb: 7))
        #expect(DownloadKey.of(entry(id: 1, match: m)).text == "m:7")
    }

    @Test func episodeKey() {
        let m = LibraryMatch(tmdbID: 9, mediaType: .tv, season: 2, episode: 5, confidence: 1)
        #expect(DownloadKey.of(entry(id: 1, match: m)) == .episode(tmdb: 9, season: 2, episode: 5))
        #expect(DownloadKey.of(entry(id: 1, match: m)).text == "e:9:2:5")
    }

    @Test func unmatchedFileUsesItsID() {
        #expect(DownloadKey.of(entry(id: 42, match: nil)) == .file(42))
        #expect(DownloadKey.file(42).text == "42")
        let noEpisode = LibraryMatch(tmdbID: 9, mediaType: .tv, season: nil, episode: nil, confidence: 1)
        #expect(DownloadKey.of(entry(id: 5, match: noEpisode)) == .file(5))
    }
}

@Suite struct DownloadQueueTests {
    private func keys(_ n: Int) -> [DownloadKey] { (1...n).map { .movie(tmdb: $0) } }

    private func filled(_ n: Int) -> DownloadQueue {
        var q = DownloadQueue()
        for (i, k) in keys(n).enumerated() { _ = q.enqueue(k, fileID: Int64(i + 1)) }
        return q
    }

    @Test func refusesASecondCopyOfTheSameTitle() {
        var q = DownloadQueue()
        let r1 = q.enqueue(.movie(tmdb: 1), fileID: 10)
        #expect(r1)
        let r2 = q.enqueue(.movie(tmdb: 1), fileID: 11)
        #expect(!r2)
        q.started(.movie(tmdb: 1))
        let r3 = q.enqueue(.movie(tmdb: 1), fileID: 11)
        #expect(!r3)
        q.finished(.movie(tmdb: 1), phase: .done)
        let r4 = q.enqueue(.movie(tmdb: 1), fileID: 11)
        #expect(!r4)
    }

    @Test func runsThreeFirstInFirstOut() {
        var q = filled(5)
        #expect(q.toStart() == Array(keys(5).prefix(3)))
        for k in q.toStart() { q.started(k) }
        #expect(q.toStart().isEmpty)
        q.finished(keys(5)[1], phase: .done)
        #expect(q.toStart() == [keys(5)[3]])
    }

    @Test func aFailureFreesASlotAndCanBeRetried() {
        var q = filled(4)
        for k in q.toStart() { q.started(k) }
        q.finished(keys(4)[0], phase: .failed(.other))
        #expect(q.toStart() == [keys(4)[3]])
        let r5 = q.enqueue(keys(4)[0], fileID: 1)
        #expect(r5)
    }

    @Test func pauseKeepsItsPlaceAndResumeRequeuesThere() {
        var q = filled(5)
        for k in q.toStart() { q.started(k) }
        q.pause(keys(5)[3])
        q.finished(keys(5)[0], phase: .done)
        #expect(q.toStart() == [keys(5)[4]])
        q.resume(keys(5)[3])
        #expect(q.toStart() == [keys(5)[3]])
    }

    @Test func pauseAllAndResumeAll() {
        var q = filled(4)
        for k in q.toStart() { q.started(k) }
        q.pauseAll()
        #expect(q.toStart().isEmpty)
        #expect(keys(4).allSatisfy { q.status(of: $0) == .paused })
        q.resumeAll()
        #expect(q.toStart() == Array(keys(4).prefix(3)))
    }

    @Test func connectionLossWaitsAndComesBack() {
        var q = filled(4)
        for k in q.toStart() { q.started(k) }
        q.connectionChanged(online: false)
        #expect(keys(4).prefix(3).allSatisfy { q.status(of: $0) == .waitingForConnection })
        #expect(q.toStart().isEmpty)
        q.connectionChanged(online: true)
        #expect(q.toStart() == Array(keys(4).prefix(3)))
    }

    @Test func pausedStaysPausedAcrossConnectionChanges() {
        var q = filled(1)
        q.pause(keys(1)[0])
        q.connectionChanged(online: false)
        q.connectionChanged(online: true)
        #expect(q.status(of: keys(1)[0]) == .paused)
    }

    @Test func restoreTurnsGhostRunningBackIntoLine() throws {
        var q = filled(5)
        for k in q.toStart() { q.started(k) }
        q.connectionChanged(online: false)
        q.connectionChanged(online: true)
        for k in q.toStart() { q.started(k) }
        var back = try JSONDecoder().decode(DownloadQueue.self, from: JSONEncoder().encode(q))
        #expect(back.toStart().isEmpty)   // three ghosts block the line
        back.restore(online: true)
        #expect(back.toStart() == Array(keys(5).prefix(3)))
        #expect(back.status(of: keys(5)[0]) == .waiting)
    }

    @Test func restoreOfflineWaitsForTheConnection() {
        var q = filled(3)
        for k in q.toStart() { q.started(k) }
        q.restore(online: false)
        #expect(keys(3).allSatisfy { q.status(of: $0) == .waitingForConnection })
        #expect(q.toStart().isEmpty)
        q.connectionChanged(online: true)
        #expect(q.toStart() == keys(3))
    }

    @Test func restoreKeepsPausedAndDone() {
        var q = filled(3)
        q.started(keys(3)[0]); q.finished(keys(3)[0], phase: .done)
        q.pause(keys(3)[1])
        q.restore(online: true)
        #expect(q.status(of: keys(3)[0]) == .done)
        #expect(q.status(of: keys(3)[1]) == .paused)
        #expect(q.status(of: keys(3)[2]) == .waiting)
    }

    @Test func lateFailureOrCancelDoesNotRemoveAPausedItem() {
        var q = filled(2)
        q.started(keys(2)[0])
        q.pause(keys(2)[0])
        q.finished(keys(2)[0], phase: .failed(.other))
        q.finished(keys(2)[0], phase: .removed)
        #expect(q.status(of: keys(2)[0]) == .paused)
        #expect(q.items.map(\.key) == keys(2))
    }

    @Test func finishedDoesNotUndoDone() {
        var q = filled(1)
        q.started(keys(1)[0]); q.finished(keys(1)[0], phase: .done)
        q.finished(keys(1)[0], phase: .failed(.other))
        #expect(q.status(of: keys(1)[0]) == .done)
    }

    @Test func finishedWaitingForConnectionAndPaused() {
        var q = filled(2)
        q.started(keys(2)[0]); q.started(keys(2)[1])
        q.finished(keys(2)[0], phase: .waitingForConnection)
        q.finished(keys(2)[1], phase: .paused)
        #expect(q.status(of: keys(2)[0]) == .waitingForConnection)
        #expect(q.status(of: keys(2)[1]) == .paused)
        q.connectionChanged(online: true)
        #expect(q.status(of: keys(2)[0]) == .waiting)
    }

    @Test func removeDropsTheItem() {
        var q = filled(3)
        q.remove(keys(3)[1])
        #expect(q.items.map(\.key) == [keys(3)[0], keys(3)[2]])
        #expect(q.status(of: keys(3)[1]) == nil)
        let again = q.enqueue(keys(3)[1], fileID: 2)
        #expect(again)
    }

    @Test func enqueueWhileOfflineWaitsButDoesNotStart() {
        var q = DownloadQueue()
        q.connectionChanged(online: false)
        let ok = q.enqueue(.movie(tmdb: 1), fileID: 1)
        #expect(ok)
        #expect(q.status(of: .movie(tmdb: 1)) == .waiting)
        #expect(q.toStart().isEmpty)
        q.connectionChanged(online: true)
        #expect(q.toStart() == [.movie(tmdb: 1)])
    }

    @Test func invalidTransitionsAreNoOps() {
        var q = filled(2)
        q.started(keys(2)[0])
        q.started(keys(2)[0])                      // already running
        q.resume(keys(2)[1])                       // not paused
        q.started(.movie(tmdb: 99))                // unknown
        q.pause(.movie(tmdb: 99)); q.resume(.movie(tmdb: 99))
        #expect(q.status(of: keys(2)[0]) == .running)
        #expect(q.status(of: keys(2)[1]) == .waiting)
        q.finished(keys(2)[0], phase: .done)
        q.started(keys(2)[0]); q.pause(keys(2)[0])  // done stays done
        #expect(q.status(of: keys(2)[0]) == .done)
    }

    @Test func fileIDLookup() {
        let q = filled(2)
        #expect(q.fileID(of: keys(2)[1]) == 2)
        #expect(q.fileID(of: .movie(tmdb: 50)) == nil)
    }

    @Test func codableRoundTrip() throws {
        var q = filled(4)
        for k in q.toStart() { q.started(k) }
        q.pause(keys(4)[1])
        q.connectionChanged(online: false)
        let back = try JSONDecoder().decode(DownloadQueue.self, from: JSONEncoder().encode(q))
        #expect(back == q)
    }

    @Test func phaseRoundTrip() throws {
        for phase: DownloadPhase in [.waiting, .downloading(progress: 0.5), .failed(.noSpace), .removed, .converting] {
            #expect(try JSONDecoder().decode(DownloadPhase.self, from: JSONEncoder().encode(phase)) == phase)
        }
    }
}

@Suite struct DownloadProblemTests {
    private func failure(_ e: Error) -> DownloadFailure { DownloadProblemMapper.failure(for: e) }

    @Test func theAppsRealOfflineErrorWaitsForTheConnection() async throws {
        // What HTTPClient throws when the device is offline (a URLError other than timeout/cancel).
        struct Offline: HTTPTransport {
            let code: URLError.Code
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(code) }
        }
        for code in [URLError.Code.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .cannotFindHost,
                     .cannotConnectToHost, .dnsLookupFailed, .internationalRoamingOff] {
            let client = HTTPRequester(service: "putio", transport: Offline(code: code))
            do {
                _ = try await client.data(URLRequest(url: URL(string: "https://api.put.io/x")!))
                Issue.record("should throw")
            } catch {
                #expect(error as? AppError == .offline(service: "putio"))
                #expect(failure(error) == .connectionLost)
            }
        }
    }

    @Test func cancellationIsItsOwnResult() async {
        #expect(failure(CancellationError()) == .cancelled)
        #expect(failure(URLError(.cancelled)) == .cancelled)
        #expect(failure(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)) == .cancelled)
    }

    @Test func hostFailuresAreConnectionLoss() {
        for code in [NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed] {
            #expect(failure(NSError(domain: NSURLErrorDomain, code: code)) == .connectionLost)
        }
    }

    @Test func failureWrapsProblems() {
        #expect(failure(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))) == .problem(.noSpace))
        #expect(failure(AppError.http(service: "putio", status: 404)) == .problem(.goneFromPutio))
        #expect(failure(NSError(domain: "x", code: 1)) == .problem(.other))
    }

    @Test func connectionLossIsNil() {
        for code in [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut] {
            #expect(failure(NSError(domain: NSURLErrorDomain, code: code)) == .connectionLost)
        }
        #expect(failure(AppError.timeout(service: "putio")) == .connectionLost)
    }

    @Test func outOfSpace() {
        #expect(failure(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)) == .problem(.noSpace))
        #expect(failure(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))) == .problem(.noSpace))
        let wrapped = NSError(domain: "AVFoundationErrorDomain", code: -11800,
                              userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        #expect(failure(wrapped) == .problem(.noSpace))
    }

    @Test func noLinkFromPutio() {
        #expect(failure(AppError.http(service: "putio", status: 404)) == .problem(.goneFromPutio))
        #expect(failure(AppError.decoding(service: "putio", detail: "bad url")) == .problem(.goneFromPutio))
    }

    @Test func everythingElseIsOther() {
        #expect(failure(AppError.http(service: "putio", status: 500)) == .problem(.other))
        #expect(failure(NSError(domain: "x", code: 1)) == .problem(.other))
        #expect(failure(NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse)) == .problem(.other))
    }

    @Test func exactMessages() {
        #expect(DownloadProblem.noSpace.message == "Not enough space on this device")
        #expect(DownloadProblem.goneFromPutio.message == "This file is no longer in put.io")
        #expect(DownloadProblem.other.message == "Couldn't download. Tap to try again.")
        #expect(DownloadPhase.waitingForConnection.label == "Waiting for a connection")
        #expect(DownloadPhase.converting.label == "Converting for Mac…")
        #expect(DownloadPhase.removed.label == "Removed from this device")
    }
}

@Suite struct DownloadDuplicateTests {
    @Test func playedLastWins() {
        let copies = [DownloadRecordSummary(fileID: 1, bytes: 900), DownloadRecordSummary(fileID: 2, bytes: 100),
                      DownloadRecordSummary(fileID: 3, bytes: 500)]
        let played: [Int64: Date] = [2: Date(timeIntervalSince1970: 200), 3: Date(timeIntervalSince1970: 100)]
        #expect(DownloadDuplicates.keep(copies, lastPlayed: played) == 2)
    }

    @Test func playedBeatsNeverPlayedEvenWhenSmaller() {
        let copies = [DownloadRecordSummary(fileID: 1, bytes: 900), DownloadRecordSummary(fileID: 2, bytes: 100)]
        #expect(DownloadDuplicates.keep(copies, lastPlayed: [2: Date()]) == 2)
    }

    @Test func largerWhenNonePlayed() {
        let copies = [DownloadRecordSummary(fileID: 1, bytes: 100), DownloadRecordSummary(fileID: 2, bytes: 900)]
        #expect(DownloadDuplicates.keep(copies, lastPlayed: [:]) == 2)
    }

    @Test func emptyHasNoCopyToKeep() {
        #expect(DownloadDuplicates.keep([], lastPlayed: [:]) == nil)
    }

    @Test func tieIsStable() {
        let copies = [DownloadRecordSummary(fileID: 5, bytes: 100), DownloadRecordSummary(fileID: 4, bytes: 100)]
        #expect(DownloadDuplicates.keep(copies, lastPlayed: [:]) == 4)
    }
}
