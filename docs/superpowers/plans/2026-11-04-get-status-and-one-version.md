# Get Status, Already-Added, One Version, Longest-Unseen Make Room — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Tester feedback on build 48. Delete the longest-unseen download first, show Get progress and status marks,
report "already added" in plain words, and keep one version per title.

**Architecture:**
- Pure planners in AMDBKit (`RoomPlanner`, the new `VersionReplacer`), tested with Swift Testing.
- `TransferMonitor` acts on them: checks before sending, cancels, and replaces after a transfer is ready.
- One shared SwiftUI `DownloadMark` is used by both apps.

**Tech Stack:** Swift 6, SwiftUI (iOS / tvOS / Catalyst), Swift Testing, AMDBCore package.

Spec: `docs/superpowers/specs/2026-11-04-get-status-and-one-version-design.md`

## Global Constraints

- Nothing is deleted from put.io without either the make-room confirmation (part A), or the "Keep one version" setting
  plus a new copy that is ready and passed `DownloadCheck` (part D).
- Deletes go to put.io's Trash (`putio.deleteFiles`).
- `AppSettings.keepOneVersion` defaults to true. Older saved settings decode it as true.
- No message shown to people contains `http(service:`.
- The downloading text is `"42% · 5.1 MB/s"`. The speed is omitted when unknown or 0. When stalled, it reads
  `"Stalled: no peers"`.
- Messages:
  - "Already downloading: 42%.";
  - "Already in your put.io.";
  - "put.io refused this version. Try another one.";
  - "Replaced the old version. It's in put.io's Trash."
- Make-room row detail:
  - "Last watched <relative>";
  - "Never watched · added <date>".
- Season Get line: "Getting Season 3 · 42% · 5.1 MB/s".
- Marks:
  - ready: `checkmark.circle.fill` in `Theme.good` (green);
  - downloading: `clock.fill` in orange;
  - failed: `exclamationmark.circle.fill` in red.
- Never tap Get / Download on the user's signed-in account in the simulator. Check in demo mode only.
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

Test command (package): `cd AMDBCore && swift test 2>&1 | tail -5`. Filter: `swift test --filter <SuiteName>`.

---

### Task 1: Make room by download, longest unseen first

**Files:**
- Modify: `AMDBCore/Sources/AMDBKit/MakeRoom.swift`, `AMDBCore/Sources/AMDBKit/RoomKeeper.swift` (fills `lastSeen`)
- Modify: `App/iOS/Versions/MakeRoomSheet.swift`, `App/tvOS/TVMakeRoomView.swift` (row detail)
- Test: `AMDBCore/Tests/AMDBKitTests/MakeRoomPlannerTests.swift`

**Interfaces:**
- Produces:
  - `RoomPlanner.Rules.lastSeen: [Int64: Date]`;
  - `RoomCandidate.lastSeen: Date?` (seen, or else added);
  - `RoomCandidate.seenAt: Date?`;
  - `RoomCandidate.seasons: [Int]`;
  - `RoomCandidate.seenText(now:) -> String`;
  - `RoomPlanner.downloadFolder(chain:byID:tvRoots:) -> Int64?`;
  - `LibraryIndex.lastSeen(fileIDs:log:) -> [Int64: Date]`.

**Rules:**
- A video's download folder is found by walking its chain from the top (the root's child) downward:
  - Under a TV root, skip the first folder (the show), then skip a following folder named `^season\s*\d+$`
    (case-insensitive).
  - The next folder is the download. Under Movies, the first folder is the download.
- A video with a download folder groups under it, unless that folder is busy (or holds a busy folder) or holds an
  unknown folder. In those cases, or when the video has no download folder, today's rule applies: the highest whole
  folder, else the file.
- Kind:
  - every video is one movie → `.movie`;
  - all the same show → `.season`, with `seasons` sorted unique; one episode alone → `.episode`;
  - mixed → `.other`, titled with the folder name.
- `detail`:
  - one season → "Season N";
  - consecutive seasons → "Seasons 1–10";
  - other several seasons → "N seasons";
  - an episode → "S3 E1".
- Ordering: `lastSeen` ascending, where `lastSeen = seenAt ?? addedAt`; nil goes last; then by id.

- [ ] **Step 1: Update and add the failing tests.** In `MakeRoomPlannerTests`:
  - Replace `watchedFirstThenUnwatchedOldestAddedFirst` with:

```swift
    @Test func longestUnseenFirstWithAddedDateWhenNeverWatched() {
        // No watch dates: everything orders by when put.io got it. The Collection folder is one download.
        var ids = RoomPlanner.candidates(entries: RoomFixture.entries, folders: RoomFixture.folders, rules: RoomFixture.rules).map(\.id)
        #expect(ids == [22, 23, 211, 212, 15, 11, 12])
        // Season 1 watched yesterday goes last; the never-watched loose movie (Feb '26) is now before it.
        var rules = RoomFixture.rules
        rules.lastSeen = [222: Date(timeIntervalSince1970: 1_793_000_000)]
        ids = RoomPlanner.candidates(entries: RoomFixture.entries, folders: RoomFixture.folders, rules: rules).map(\.id)
        #expect(ids == [23, 211, 212, 15, 11, 12, 22])
        #expect(RoomPlanner.candidates(entries: RoomFixture.entries, folders: RoomFixture.folders, rules: rules)
            .first { $0.id == 22 }?.seenAt == Date(timeIntervalSince1970: 1_793_000_000))
    }

    @Test func aWholeSeriesDownloadIsOneCandidateKeptWhileAnyEpisodeIsInProgress() {
        // TV Series/Friends/Friends.Complete/ S01E01, S02E01 (one download, two seasons).
        var folders = RoomFixture.folders
        folders += [RoomFixture.folder(40, "Friends", parent: 20), RoomFixture.folder(41, "Friends.Complete", parent: 40, size: 5000)]
        func friends(_ id: Int64, _ s: Int) -> LibraryEntry {
            LibraryEntry(file: RoomFixture.video(id, "Friends.S0\(s)E01.mkv", parent: 41, size: 2000, added: "2025-05-01T00:00:00"),
                         match: LibraryMatch(tmdbID: 1668, mediaType: .tv, season: s, episode: 1, confidence: 1, title: "Friends",
                                             posterPath: nil, backdropPath: nil), folderName: nil)
        }
        let entries = RoomFixture.entries + [friends(411, 1), friends(412, 2)]
        let pack = RoomPlanner.candidates(entries: entries, folders: folders, rules: RoomFixture.rules).first { $0.id == 41 }
        #expect(pack?.fileIDs.sorted() == [411, 412] && pack?.kind == .season && pack?.seasons == [1, 2])
        #expect(pack?.detail == "Seasons 1–2" && pack?.size == 5000)
        var rules = RoomFixture.rules
        rules.positions[412] = 600
        let ids = RoomPlanner.candidates(entries: entries, folders: folders, rules: rules).flatMap { [$0.id] + $0.fileIDs }
        #expect(!ids.contains(41) && !ids.contains(411) && !ids.contains(412))
    }
```

  - In `seasonFoldersGoWholeAndLooseEpisodesAlone`, replace `#expect(!candidates.contains { $0.id == 15 })` with
    `#expect(candidates.first { $0.id == 15 }?.fileIDs.sorted() == [151, 152] && candidates.first { $0.id == 15 }?.kind == .other)`.
  - In `keepsTheSeasonBeingGotButNotTheShowsOtherSeasons`, the expected lists become `[22, 23, 15, 11, 12]` and
    `[15, 11, 12]`.
  - In `suggestsTheFewestFromTheFront`, `plan.chosen([12, 22])` stays `[22, 12]`.
  - In `notEnoughEvenWithEverythingSuggestsNothing`, `available` becomes `6000 + 2500 + 4100 + 1000 + 1000 + 2000 + 1500`.

- [ ] **Step 2: Run** `swift test --filter MakeRoomPlannerTests`. Expected: FAIL (`lastSeen` missing, the Collection
  is split).
- [ ] **Step 3: Implement in `MakeRoom.swift`.**
  - Add `lastSeen` to `Rules` (init param `lastSeen: [Int64: Date] = [:]`).
  - Add `seenAt`, `seasons` and the computed `lastSeen` to `RoomCandidate` (init params `seenAt: Date? = nil`,
    `seasons: [Int] = []`).
  - Add `downloadFolder`. Group by the download folder first, as in the rules above.
  - Compute `seenAt = items.compactMap { rules.lastSeen[$0.id] }.max()`.
  - Replace `deletedFirst` with:

```swift
    /// Longest unseen first: last watched, or when put.io got it if never (no date: last); then by id.
    static func deletedFirst(_ a: RoomCandidate, _ b: RoomCandidate) -> Bool {
        switch (a.lastSeen, b.lastSeen) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return a.id < b.id
        }
    }
```

  - The `detail` logic for several seasons:

```swift
    public var detail: String? {
        if seasons.count > 1 {
            let consecutive = zip(seasons, seasons.dropFirst()).allSatisfy { $1 == $0 + 1 }
            return consecutive ? "Seasons \(seasons[0])–\(seasons[seasons.count - 1])" : "\(seasons.count) seasons"
        }
        switch (season, episode) {
        case let (season?, episode?): return "S\(season) E\(episode)"
        case let (season?, nil): return "Season \(season)"
        default: return nil
        }
    }

    public func seenText(now: Date = Date()) -> String {
        if let seenAt {
            return "Last watched " + RelativeDateTimeFormatter().localizedString(for: seenAt, relativeTo: now)
        }
        guard let addedAt else { return "Never watched" }
        return "Never watched · added \(addedAt.formatted(date: .abbreviated, time: .omitted))"
    }
```

- [ ] **Step 4: Fill `lastSeen`.**
  - In `LibraryIndex+Positions.swift`, add:

```swift
    /// When each file was last watched, as far as anything here knows (positions, watched marks, the watch log).
    public func lastSeen(fileIDs: [Int64], log: [WatchLogEntry]) -> [Int64: Date] {
        var seen: [Int64: Date] = [:]
        func note(_ id: Int64, _ date: Date?) { if let date, date > (seen[id] ?? .distantPast) { seen[id] = date } }
        for id in fileIDs { note(id, positions[id]?.watchedAt); note(id, positions[id]?.finishedAt) }
        let wanted = Set(fileIDs)
        for entry in log where wanted.contains(entry.fileID) { note(entry.fileID, entry.at) }
        return seen
    }
```

  - In `RoomKeeper`, where `Rules` is built, set `lastSeen: library.lastSeen(fileIDs: library.entries.map(\.id), log: watchLog?() ?? [])`.
  - Add `@ObservationIgnored public var watchLog: (() -> [WatchLogEntry])?`, wired in AppModel to `{ [weak self] in self?.watchLogSync.pull() ?? [] }`
    (use the existing WatchLogSync property name).
- [ ] **Step 5: Update the rows.** The iOS `MakeRoomSheet` row detail (line ~179) and the tvOS `TVMakeRoomView` row
  use `candidate.seenText()` instead of the watched / added text.
- [ ] **Step 6: Run** `swift test --filter MakeRoom`. Expected: PASS. Then the full package: PASS.
- [ ] **Step 7: Commit** "Make room: one download at a time, longest unseen first".

### Task 2: Season downloads cover their episodes; status text with speed

**Files:**
- Modify: `AMDBCore/Sources/AMDBKit/TransferMonitor.swift`
- Test: `AMDBCore/Tests/AMDBKitTests/TransferMonitorTests.swift`, `TitleModelTests.swift`

**Interfaces:**
- Produces:
  - `TrackedTransfer.speed: Int64?`;
  - `TrackedTransfer.statusText: String`;
  - `TransferMonitor.season(tmdbID:season:) -> TrackedTransfer?` (running only);
  - `latest(tmdbID:season:episode:)` falls back to a season transfer for an episode.

- [ ] **Step 1: Write the failing tests.**

```swift
    @Test func aSeasonDownloadShowsForEachOfItsEpisodes() async throws {
        let rig = Rig()
        let season = TransferTarget(tmdbID: 1, kind: .tv, title: "Severance", posterPath: nil, backdropPath: nil, season: 2, episode: nil)
        let tracked = try await rig.monitor.send(makeRelease("s", seeders: 5, name: "Severance.S02.1080p"), target: season)
        rig.monitor.stop()
        #expect(rig.monitor.latest(tmdbID: 1, season: 2, episode: 4)?.id == tracked.id)
        #expect(rig.monitor.latest(tmdbID: 1, season: 3, episode: 1) == nil)
        #expect(rig.monitor.season(tmdbID: 1, season: 2)?.id == tracked.id)
        // An episode's own download wins over the season's.
        let one = TransferTarget(tmdbID: 1, kind: .tv, title: "Severance", posterPath: nil, backdropPath: nil, season: 2, episode: 4)
        let own = try await rig.monitor.send(makeRelease("e", seeders: 5, name: "Severance.S02E04"), target: one)
        rig.monitor.stop()
        #expect(rig.monitor.latest(tmdbID: 1, season: 2, episode: 4)?.id == own.id)
        #expect(rig.monitor.latest(tmdbID: 1, season: 2, episode: 5)?.id == tracked.id)
    }

    @Test func statusTextShowsPercentAndSpeed() {
        let pending = PendingTransfer(transferID: 1, tmdbID: 1, kind: .movie, title: "X", posterPath: nil, backdropPath: nil,
                                      season: nil, episode: nil, createdAt: Date(), link: "magnet:")
        var item = TrackedTransfer(pending: pending, transfer: PutioTransfer(id: 1, status: "DOWNLOADING", percentDone: 42, downSpeed: 5_100_000),
                                   phase: .downloading)
        #expect(item.statusText == "42% · 5.1 MB/s")
        item.transfer = PutioTransfer(id: 1, status: "DOWNLOADING", percentDone: 42, downSpeed: 0)
        #expect(item.statusText == "42%")
        item.isStalled = true
        #expect(item.statusText == "Stalled: no peers")
    }
```

- [ ] **Step 2: Run** `swift test --filter TransferMonitorTests`. Expected: FAIL.
- [ ] **Step 3: Implement.**

```swift
    public var speed: Int64? { transfer?.downSpeed }
    /// "42% · 5.1 MB/s" (no speed when put.io doesn't say or it's 0), or "Stalled: no peers".
    public var statusText: String {
        if isStalled { return "Stalled: no peers" }
        guard let speed, speed > 0 else { return "\(percent)%" }
        return "\(percent)% · \(ByteCountFormatter.string(fromByteCount: speed, countStyle: .decimal))/s"
    }
```

```swift
    public func latest(tmdbID: Int, season: Int? = nil, episode: Int? = nil) -> TrackedTransfer? {
        if let own = tracked.last(where: { $0.pending.tmdbID == tmdbID && $0.pending.season == season && $0.pending.episode == episode }) {
            return own
        }
        // An episode inside a season download that's still running.
        guard episode != nil, let season else { return nil }
        return self.season(tmdbID: tmdbID, season: season)
    }

    /// The season download running for `season` (not finished or failed).
    public func season(tmdbID: Int, season: Int) -> TrackedTransfer? {
        tracked.last { $0.pending.tmdbID == tmdbID && $0.pending.season == season && $0.pending.episode == nil && !$0.notified }
    }
```

  Only a *running* season transfer covers its episodes, so a finished pack that lacked an episode doesn't mark that
  episode as failed.
- [ ] **Step 4: Run** the tests. Expected: PASS. Then the full package.
- [ ] **Step 5: Commit** "A season download shows on its episodes; status text with speed".

### Task 3: Already added, refused, and readable errors

**Files:**
- Modify: `AMDBCore/Sources/AMDBKit/TransferMonitor.swift`, `AMDBCore/Sources/AMDBCore/Networking/HTTP.swift`
- Modify: `AMDBCore/Tests/AMDBKitTests/Support/Fakes.swift` (`addTransfer` sets `hash`; refuses a duplicate with 400
  like put.io; `var refuseAll = false`)
- Test: `TransferMonitorTests.swift`, `AMDBCore/Tests/AMDBCoreTests/HTTPTests` (or the existing AppError tests)

**Interfaces:**
- Produces:
  - `public enum AlreadyAdded: Error, LocalizedError { case downloading(TrackedTransfer), inPutio }`;
  - `public struct GetRefused: Error, LocalizedError`;
  - `public extension Error { var userMessage: String }`:
    - `AppError` → `.message`;
    - `AlreadyAdded` / `GetRefused` / `NotEnoughSpace` → their text;
    - other → `localizedDescription`.

- [ ] **Step 1: Write the failing tests.**

```swift
    @Test func aReleaseAlreadyDownloadingIsntSentAgain() async throws {
        let rig = Rig()
        let release = makeRelease("a", seeders: 10, name: "Dune.Part.Two.2024.1080p")
        let first = try await rig.monitor.send(release, target: target)
        rig.monitor.stop()
        rig.putio.setTransfer(PutioTransfer(id: first.id, status: "DOWNLOADING", percentDone: 42, hash: String(repeating: "a", count: 40)))
        await #expect(throws: AlreadyAdded.self) { try await rig.monitor.send(release, target: target) }
        #expect(rig.putio.added.count == 1)
        do { _ = try await rig.monitor.send(release, target: target) } catch { #expect(error.userMessage == "Already downloading: 42%.") }
    }

    @Test func aReleaseFinishedOnPutioSaysItsThere() async throws {
        let rig = Rig()
        rig.putio.setTransfer(PutioTransfer(id: 77, status: "COMPLETED", percentDone: 100, hash: String(repeating: "a", count: 40), fileId: 9))
        do {
            _ = try await rig.monitor.send(makeRelease("a", seeders: 1, name: "Dune"), target: target)
            Issue.record("sent")
        } catch { #expect(error.userMessage == "Already in your put.io.") }
        #expect(rig.putio.added.isEmpty)
    }

    @Test func aRefusalIsSaidPlainlyAndNotRetriedInAnotherFolder() async throws {
        let rig = Rig()
        rig.putio.refuseAll = true
        do {
            _ = try await rig.monitor.send(makeRelease("z", seeders: 1, name: "Dune"), target: target)
            Issue.record("sent")
        } catch {
            #expect(error.userMessage == "put.io refused this version. Try another one.")
            #expect(!error.userMessage.contains("http("))
        }
        #expect(rig.putio.createdFolders == ["Movies"])   // no second folder lookup
    }
```

- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement in `send`,** after the space check:
  1. `if let hash = release.infoHash`, look in `tracked` (not notified, same normalized hash via
     `Magnet.normalize(transfer.hash)`), then in `(try? await putio.transfers()) ?? []`.
     - A running match → start tracking it if needed (a `PendingTransfer` for `target`), then throw `.downloading`.
     - A COMPLETED / SEEDING match → throw `.inPutio`.
  2. The `catch AppError.http` folder retry becomes `catch AppError.http(_, status) where status == 404 || status == 410`.
  3. A `catch AppError.http(_, 400)` re-reads `transfers()`: a match throws `AlreadyAdded`; otherwise it throws
     `GetRefused()`.
- [ ] **Step 4: Replace raw error text on every screen.** `"\(error)"` and `error.message` usages become
  `error.userMessage`:
  - tvOS: `TVVersionsView.swift:142`, `TVTitleView.swift:234/421`, `TVPlayer.swift:625`;
  - iOS: `ActionViews.swift:91/300`, `PlayerScreen.swift:479`, `VersionsSheet`;
  - shared: `SeasonQuestion.swift:49`.
  `SmartGetResult.failed` carries an `Error`, or `AppError`; widen it to `any Error` if needed. Messages that started
  with "put.io didn't take it:" now show `userMessage` alone when the error is `AlreadyAdded`.
- [ ] **Step 5: Run** the package tests. Expected: PASS.
- [ ] **Step 6: Commit** "Already added and refused Gets say so plainly; no raw error text".

### Task 4: VersionReplacer and the Keep one version setting

**Files:**
- Create: `AMDBCore/Sources/AMDBKit/VersionReplacer.swift`
- Modify: `AMDBCore/Sources/AMDBKit/AppSettings.swift` (`keepOneVersion`, coding key, `decodeIfPresent ?? true`)
- Test: `AMDBCore/Tests/AMDBKitTests/VersionReplacerTests.swift`, `SettingsAndTokensTests.swift`

**Interfaces:**
- Produces:

```swift
public enum VersionReplacer {
    /// Running transfers a new Get for `target` replaces: same movie; same episode; a season Get replaces that
    /// season's own and its episodes' downloads. An episode Get never replaces a season download.
    public static func superseded(by target: TransferTarget, running: [TrackedTransfer]) -> [TrackedTransfer]
    /// What goes once `newIDs` (the new download's videos) are ready: per old copy, delete `unit` (whole download)
    /// or the file alone.
    public struct Removal: Sendable, Hashable { public let deleteID: Int64; public let oldFileIDs: [Int64]; public let carryFrom: Int64? }
    public static func removals(newEntries: [LibraryEntry], library: [LibraryEntry], folders: [PutioFile],
                                topLevelFolders: [String]) -> [Removal]
}
```

  Content key: a movie is `"movie-<tmdb>"`, an episode is `"tv-<tmdb>-s<S>e<E>"`. Old copies are entries sharing a key
  with a new entry, minus the new ids.

  Grouping: an old copy's download folder (`RoomPlanner.downloadFolder`) when every library video in that folder is an
  old copy being replaced; otherwise the file alone. One `Removal` per delete id.

  `carryFrom` is the old file to carry watch state from, used by Task 5.
- [ ] **Step 1: Write the failing tests.**
  - movie: the old folder goes whole;
  - an episode inside a season pack: only that file goes;
  - a new season pack: the old season download goes whole when all its episodes are replaced;
  - no old copy: no removals;
  - `superseded`:
    - a movie replaces a running movie transfer;
    - an episode Get leaves a running season transfer;
    - a season Get replaces the season's and its episodes' transfers;
    - a different season is untouched.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** Settings test: `keepOneVersion` defaults to true and decodes when missing.
- [ ] **Step 5: Run.** PASS.
- [ ] **Step 6: Commit** "VersionReplacer decides what a new version replaces; Keep one version setting".

### Task 5: TransferMonitor keeps one version

**Files:**
- Modify: `AMDBCore/Sources/AMDBKit/TransferMonitor.swift`, `AMDBCore/Sources/AMDBKit/LibraryIndex+Positions.swift`,
  `AMDBCore/Sources/AMDBKit/AppModel.swift`
- Test: `AMDBCore/Tests/AMDBKitTests/TransferMonitorTests.swift`

**Interfaces:**
- Produces:
  - `TransferMonitor.keepOneVersion: Bool` (set from settings in AppModel);
  - `TransferEvent.replaced(count: Int)`;
  - `LibraryIndex.carryWatchState(from:to:)`;
  - `LibraryIndex.isPlayingNow(fileID:now:)`, which returns true when a `.device` position was saved here in the last
    120 s.
- [ ] **Step 1: Write the failing tests.**
  - **Sending a second movie version:**
    - cancels the first (it's gone from the fake's transfers and from `tracked`);
    - deletes its partial `fileId` if set;
    - with the setting off, cancels nothing.
  - **A refused send** (`AlreadyAdded`) cancels nothing.
  - **After ready:**
    - the old movie folder is in `putio.deleted`;
    - the library forgot it;
    - the new file's position equals the old one's when the old one was watched later;
    - a `.replaced(count: 1)` event is emitted;
    - with the setting off, nothing is deleted;
    - an old copy playing now is kept.
- [ ] **Step 2: Run.** FAIL.
- [ ] **Step 3: Implement.**
  - **In `send`,** after the checks and before `addTransfer`, if `keepOneVersion`:
    - for each `VersionReplacer.superseded(...)`: `try? await putio.cancelTransfers(ids:)`;
    - if `transfer.fileId` is set (or `findSaved` finds one), `try? await putio.deleteFiles`;
    - then `forget(id)`.
  - **In `settle` `.completed`,** after recording into the library and before `onEvent(.ready)`, if `keepOneVersion`:
    1. Compute the new entries (the recorded ids) and call `VersionReplacer.removals(...)` with `library.entries` and
       `library.folders`.
    2. Drop removals whose files are playing now.
    3. Carry watch state.
    4. `putio.deleteFiles`, then `library.forget`.
    5. Emit `.replaced(count:)` when there are any.
  - **`carryWatchState`** copies `positions[from]` to `to` when `from`'s `watchedAt` is later than `to`'s, marks it
    pending, and schedules `sendPending()`.
- [ ] **Step 4: Run** the package tests. PASS.
- [ ] **Step 5: Commit** "Getting another version replaces the old one once the new one is ready".

### Task 6: DownloadMark and the Apple TV screens

**Files:**
- Create: `App/SharedUI/DownloadMark.swift`
- Modify:
  - `App/tvOS/TVTitleView.swift`: episode card mark; subtitle `"Getting · \(transfer.statusText)"`; season pills
    with marks; a season progress line;
  - `App/tvOS/TVVersionsView.swift`: row marks, messages; Versions stays open on `AlreadyAdded.downloading`;
  - `App/tvOS/TVSettingsView.swift`: the Keep one version toggle in Smart Get, not disabled by One-click Get;
  - `App/tvOS/TVRootView.swift`: handle `.replaced`;
  - `App/tvOS/TVMakeRoomView.swift` (from Task 1).
- `VersionsModel` gains `public func runningTransfer(_ release: Release, in monitor: TransferMonitor) -> TrackedTransfer?`
  (a hash match against tracked, not-notified transfers).

```swift
import SwiftUI

/// In put.io (green check), downloading (orange clock, "42% · 5.1 MB/s"), or failed (red).
struct DownloadMark: View {
    enum State: Equatable { case ready, downloading(String?), failed }
    let state: State
    var size: CGFloat = 20

    var body: some View {
        HStack(spacing: 6) {
            switch state {
            case .ready:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, Theme.good)
            case let .downloading(text):
                Image(systemName: "clock.fill").foregroundStyle(.orange)
                if let text { Text(text).monospacedDigit() }
            case .failed:
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.white, .red)
            }
        }
        .font(.system(size: size, weight: .semibold))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
    }

    private var label: String {
        switch state {
        case .ready: "In put.io"
        case let .downloading(text): "Downloading" + (text.map { ", \($0)" } ?? "")
        case .failed: "Didn't download"
        }
    }
}
```

  (If `Theme` isn't visible to tvOS, use the tvOS green the TV app already uses.)
- [ ] **Step 1:** Add `DownloadMark`, and include it in both app targets (check `project.yml` sources for SharedUI).
- [ ] **Step 2:** Edit the tvOS screens as listed.
- [ ] **Step 3: Build tvOS:** `xcodebuild -project AMDB.xcodeproj -scheme AMDBTV -destination 'generic/platform=tvOS Simulator' build -quiet`.
  Expected: success.
- [ ] **Step 4: Commit** "Apple TV: status marks, season progress, already-added messages, Keep one version".

### Task 7: The iPhone/iPad screens

**Files:**
- Modify:
  - `App/iOS/Title/EpisodeList.swift`: the put.io mark next to the episode title (`.downloading(transfer.statusText)`
    from `model.action`); marks in the season picker; the season progress line;
  - `App/iOS/Versions/VersionsSheet.swift`: `ReleaseRow` marks;
  - `App/iOS/Title/ActionViews.swift`, `App/iOS/Player/PlayerScreen.swift`: messages;
  - `App/iOS/Settings/SettingsView.swift`: the toggle (`accessibilityIdentifier("settings.keepOneVersion")`);
  - `App/iOS/Shell/MainView.swift`: the `.replaced` toast "Replaced the old version. It's in put.io's Trash.";
  - `App/iOS/Versions/MakeRoomSheet.swift` (from Task 1).
- [ ] **Step 1:** Make the edits.
- [ ] **Step 2: Build iOS and Catalyst.** Expected: success.
- [ ] **Step 3: Commit** "iPhone/iPad: status marks, season progress, already-added messages, Keep one version".

### Task 8: Demo mode, UI tests, verification

- [ ] **Step 1: Demo mode.** `App/SharedUI/DemoMode.swift` gains a running season transfer for the demo show
  (`DemoMode.screen == "show"`), 42 % at 5.1 MB/s, so the clocks and the season line are visible.
- [ ] **Step 2: Run the package tests** (all PASS), then the iOS UI tests (the known flaky
  `EpisodeVersionsUITests.testEpisodeMenuOffersVersions` excepted).
- [ ] **Step 3: Build** iOS, tvOS, Catalyst, and run `scripts/check-no-sources.sh` on the built apps.
- [ ] **Step 4: Check the simulator in demo mode** (iPhone and Apple TV): the show page shows the clocks, the season
  line and the Versions marks. Take screenshots.
- [ ] **Step 5: Commit** "Demo mode shows a season downloading".
