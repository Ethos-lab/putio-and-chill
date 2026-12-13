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
    @Test func connectionLossIsNil() {
        for code in [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut] {
            #expect(DownloadProblemMapper.problem(for: NSError(domain: NSURLErrorDomain, code: code)) == nil)
        }
        #expect(DownloadProblemMapper.problem(for: AppError.timeout(service: "putio")) == nil)
    }

    @Test func outOfSpace() {
        #expect(DownloadProblemMapper.problem(for: NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)) == .noSpace)
        #expect(DownloadProblemMapper.problem(for: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))) == .noSpace)
        let wrapped = NSError(domain: "AVFoundationErrorDomain", code: -11800,
                              userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        #expect(DownloadProblemMapper.problem(for: wrapped) == .noSpace)
    }

    @Test func noLinkFromPutio() {
        #expect(DownloadProblemMapper.problem(for: AppError.http(service: "putio", status: 404)) == .goneFromPutio)
        #expect(DownloadProblemMapper.problem(for: AppError.decoding(service: "putio", detail: "bad url")) == .goneFromPutio)
    }

    @Test func everythingElseIsOther() {
        #expect(DownloadProblemMapper.problem(for: AppError.http(service: "putio", status: 500)) == .other)
        #expect(DownloadProblemMapper.problem(for: NSError(domain: "x", code: 1)) == .other)
        #expect(DownloadProblemMapper.problem(for: NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse)) == .other)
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

    @Test func tieIsStable() {
        let copies = [DownloadRecordSummary(fileID: 5, bytes: 100), DownloadRecordSummary(fileID: 4, bytes: 100)]
        #expect(DownloadDuplicates.keep(copies, lastPlayed: [:]) == 4)
    }
}
