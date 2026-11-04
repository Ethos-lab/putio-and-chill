# Media Servers Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Bring Chill Player's multi-library work (Jellyfin, Plex, WebDAV, Files-app folders, browsing without put.io)
into Putio & Chill. Get is shown only with put.io plus its sources file.

**Architecture:**
- Chill Player's code commits are cherry-picked in order onto branch `media-servers`, conflicts resolved by hand.
- Adaptation commits follow: Media Servers naming, the Get gate, and put.io-only filters for Make Room and
  Keep one version.

**Tech Stack:** Swift 6, SwiftUI (iOS / tvOS / Catalyst), Swift Testing, XCUITest, xcodegen.

Spec: `docs/superpowers/specs/2026-11-04-media-servers-design.md`

## Global Constraints

- **put.io is optional.**
- **The media page is "Media Servers".** "Sources" stays the search-sources page (`search-sources.json`).
- **The Get gate.** Get & Watch, Get Whole Season, Versions / Other Versions / Choose Version, Get Next Episode, the
  Siri get offer and Settings → Smart Get appear only when put.io is connected ∧ the sources file is loaded ∧ at least
  one source is on.
- **Make Room, Keep one version and Delete from put.io** touch only put.io copies.
- **Left out:** Where to Watch, store-only changes, TMDB/Trakt replacements, "Chill Player/" folder names, the
  public-domain demo, and the OpenSubtitles own-key rule.
- **Never commit:**
  - secrets;
  - Chill Player identifiers (`app.amdb.player`, `group.app.amdb.player`);
  - the Chill Player name in anything people see.
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Cherry-picks keep their messages, with
  `(cherry picked from chill-player <hash>)` appended (`-x` style).
- **Checks after every task:**
  - `cd AMDBCore && swift test 2>&1 | grep -E "✘|error:|Test run with"`: all pass;
  - iOS and tvOS build with `ARCHS=arm64 ONLY_ACTIVE_ARCH=YES`, after `xcodegen generate -q`.

## Conflict rules (every cherry-pick)

1. **Keep Putio & Chill's features.** A hunk that deletes or edits Get, Versions, transfers, search sources, Make Room,
   Keep one version, IMDb clients, MyMoviz or AirPlay work is resolved toward chill-ipad's code. The other side's
   additions around it are kept.
2. **No player identity.** Bundle ids, App Group, the app name, "Chill Player/" folder paths and the demo catalog stay
   as in chill-ipad.
3. **Drop doc-only files** under `docs/` from mixed commits (`git rm --cached` / checkout ours).
4. **Prefer theirs for new source code** that chill-ipad lacks: `AMDBKit/Sources/*`, `AMDBCore/Jellyfin|Plex|WebDAV`,
   their tests and fixtures, and the views `SourcesView`, `TVSourcesView`, the sign-in sheets, the folder pickers.
   Naming is handled once, in Task 6.
5. **After resolving:**
   - build the package (`swift build`);
   - fix compile errors in the same commit, using `git cherry-pick --continue` after amending;
   - run the tests at the end of each task, not after every pick.

---

### Task 1: Branch and browsing without put.io

**Commits:** `edebbea d09359e 493eae7`.

- [ ] **Step 1:** `git switch -c media-servers` (from main at the spec commit).
- [ ] **Step 2:** `git cherry-pick -x edebbea`. Resolve:
  - AppModel / LibraryIndex: keep chill-ipad's code plus the signed-out paths.
  - Siri intent: keep the Get offer; it goes behind the gate in Task 7. The signed-out branch says to sign in.
  - Settings: keep chill-ipad's OpenSubtitles wording and folder names.
  - Drop `StoreScreenshotsUITests` if it only targets store screenshots.
- [ ] **Step 3:** cherry-pick `d09359e`, `493eae7`.
- [ ] **Step 4: Checks.** Plus the UI test `SignedOutUITests` on the iPhone simulator: PASS.
- [ ] **Step 5:** The commits are already made by the cherry-picks. Commit compile fixes separately as "Port: browse
  without put.io fixes".

### Task 2: Multi-source foundation and Jellyfin

**Commits** (in order):

```
e83cf6a 8c65b10 b1fd281 95982e3 90d663e 8ebe746 7bea247 736a824 1d27abb ed1337f e96f40b c9c9c51 7f18950
3e9f59d a6a15f3 fa248e8 2c5a0f4 7113eca f2f109a 006d2eb f1d4eed 7863d3a 8aba95e
```

- [ ] **Step 1:** Cherry-pick each in order, applying the conflict rules. In particular:
  - `LibraryEntry.source` and the negative ids touch LibraryIndex. Keep chill-ipad's positions, copies and
    `lastSeen` code.
  - `fa248e8` (put.io screens only with put.io) also hides chill-ipad's Get / Versions behind `putio != nil`. That's
    fine; Task 7 tightens it into the full gate.
- [ ] **Step 2: Checks.** Plus a run of the new suites: `swift test --filter "Jellyfin|Source|MultiSource"`, PASS.
- [ ] **Step 3:** Commit any fixes: "Port: sources and Jellyfin fixes".

### Task 3: Plex

**Commits:**

```
5e29ced 2d0fc2e 09046b7 db80598 85431d4 a2fd31b 90ebfaf e1ce6b3 ca1ac60 57e7af8 2df34be 3b17258
```

- [ ] **Step 1:** Cherry-pick in order, applying the conflict rules. Doc files in `2d0fc2e`, `db80598` and `3b17258`
  are dropped.
- [ ] **Step 2: Checks.** Plus `swift test --filter Plex`, PASS.
- [ ] **Step 3:** Commit fixes: "Port: Plex fixes".

### Task 4: WebDAV and folders

**Commits:**

```
c05476a 918d99f e4800c0 cf03997 c0885a0 4a73872 d98dd8e 5236fbe 2d29001 cb92295 34afc8b 761928a
```

- [ ] **Step 1:** Cherry-pick in order. Drop the doc files.
  - Folder entitlements and Info.plist keys go into chill-ipad's `project.yml` for the AMDB targets.
  - Keep chill-ipad's bundle ids and group.
- [ ] **Step 2: Checks.** Plus `swift test --filter "WebDAV|Folder"`, PASS.
- [ ] **Step 3:** Commit fixes: "Port: WebDAV and folders fixes".

### Task 5: Hermetic UI tests pass

- [ ] **Step 1:** Run the iOS UI tests. Compare against the known failures from build 48 (SearchUITests paging,
  SubtitleUITests menu, SurpriseUITests open, EpisodeVersionsUITests flaky). There must be no new failures.
- [ ] **Step 2:** Fix any new failure at its root cause (superpowers:systematic-debugging). Commit: "Port: UI tests".

### Task 6: Media Servers naming

**Files:**
- Rename: `App/iOS/Settings/SourcesView.swift` → `MediaServersView.swift`, `App/tvOS/TVSourcesView.swift` →
  `TVMediaServersView.swift`; types to `MediaServersView` / `TVMediaServersView`.
- Modify: every user-facing string from the port that names media libraries "Sources", "Source" or "sources".

- [ ] **Step 1: List the strings:**
  `git diff main...HEAD -- App | grep -nE '^\+.*"[^"]*[Ss]ources?[^"]*"'`. Each one is about media libraries unless it
  is in the search-sources page or VersionsSheet.
- [ ] **Step 2: Rename.**
  - "Sources" (media) → "Media Servers".
  - "Add a source" → "Add a media server".
  - "source" in sentences about libraries → "media server" or "library", whichever reads naturally.
  - Accessibility identifiers `settings.sources*` from the port → `settings.mediaServers*`. Update the UI tests that
    use them.
  - Settings shows two rows: "Media Servers" (every platform) and "Sources" (only with put.io, as now).
- [ ] **Step 3: Code names that clash.** If the port added an AppModel property or a `LocalStore` / `AppSettings` key
  called `sources` that clashes with search sources, rename it to `mediaServers`. Keep the type names `MediaSource`
  and `SourceRegistry`. If the port's folder `AMDBKit/Sources/` exists, `git mv` it to `AMDBKit/MediaServers/`.
- [ ] **Step 4:** Add a test in `AMDBKitTests/SettingsAndTokensTests.swift` proving search-source switches and media
  servers persist independently: a settings round trip keeps `sources` (search) and the media-server registry's saved
  servers separate.
- [ ] **Step 5: Checks.** Commit "Media Servers: the media libraries page, Sources stays search".

### Task 7: The Get gate

**Files:**
- Modify: `AMDBCore/Sources/AMDBKit/AppModel.swift` (`canGet`);
  `AMDBCore/Tests/AMDBKitTests/SearchSourcesAppTests.swift`.
- Modify: `App/iOS/Title/ActionViews.swift`, `App/iOS/Title/EpisodeList.swift`, `App/iOS/Player/PlayerScreen.swift`,
  `App/iOS/System/AMDBIntents.swift`, `App/iOS/Settings/SettingsView.swift`, `App/tvOS/TVTitleView.swift`,
  `App/tvOS/TVPlayer.swift`, `App/tvOS/TVSettingsView.swift`, `App/SharedUI/SeasonQuestion.swift` (any entry point
  found by `grep -rn "smartGet\|openVersions\|Get Whole Season\|Get & Watch\|Choose Version\|Other Versions" App`).

**Interfaces:**
- Produces: `AppModel.canGet: Bool`, observable, which is
  `putio != nil && searchSources.isLoaded && !enabledSearchSources.isEmpty` (use the loader's real "loaded" state, and
  the same enabled list `rebuildSearcher` uses).

- [ ] **Step 1: Write the failing tests** in `SearchSourcesAppTests`:

```swift
    @Test func getNeedsPutioAndTheSourcesFileWithASourceOn() async throws {
        // Signed in to put.io with the sources file: Get shows.
        let (app, _) = try await makeAppWithSourcesFile()        // existing helper in this suite (put.io + file)
        #expect(app.canGet)
        // Every source switched off: no Get.
        for recipe in app.searchSources.recipes { app.settings.setSource(recipe.id, name: recipe.name, enabled: false) }
        app.rebuildSearcher()
        #expect(!app.canGet)
    }

    @Test func noGetWithoutTheFileOrWithoutPutio() async throws {
        let (noFile, _) = try await makeAppWithoutSourcesFile()  // put.io, no search-sources.json
        #expect(!noFile.canGet)
        let signedOut = makeSignedOutApp()                        // no put.io
        #expect(!signedOut.canGet)
    }
```

  Use the suite's existing helpers. If they're named differently, adapt the calls; the assertions stay.
- [ ] **Step 2: Run:** `swift test --filter SearchSourcesAppTests`. FAIL (`canGet` missing).
- [ ] **Step 3: Implement `canGet`.**
- [ ] **Step 4: Gate every entry point.**
  - Wrap each Get / Versions / Get Whole Season / Choose Version / Other Versions / Get Next Episode control in
    `if app.canGet { … }`.
  - The Siri intent: without `canGet`, say "<title> isn't in your libraries." instead of getting.
  - Settings: show the Smart Get row only with `canGet`; show the Sources row whenever put.io is connected.
  - Title pages: when a title is in no library and `canGet` is false, show nothing to get (no empty button).
- [ ] **Step 5: UI test.** In `App/UITests/GetGateUITests.swift`:
  - demo with `-demoNoSourcesFile` (add the flag to DemoMode: the demo put.io root has no `search-sources.json`):
    the movie page has no "Get & Watch" or "Versions" button;
  - normal demo: both are there.

```swift
import XCTest

@MainActor
final class GetGateUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    func testNoGetWithoutTheSourcesFile() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "title", "-demoNoSourcesFile"]
        app.launch()
        XCTAssertTrue(app.buttons["My List"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Get & Watch"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Versions'")).firstMatch.exists)
    }

    func testGetWithTheSourcesFile() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "title"]
        app.launch()
        XCTAssertTrue(app.buttons["Get & Watch"].waitForExistence(timeout: 20))
    }
}
```

  Match the real button labels in ActionViews; check them with `grep -n 'Get & Watch' App/iOS/Title/ActionViews.swift`.
- [ ] **Step 6: Checks.** The new UI tests pass. Commit "Get shows only with put.io and its sources file".

### Task 8: put.io-only actions touch only put.io copies

**Files:**
- Modify: `AMDBCore/Sources/AMDBKit/MakeRoom.swift`, `AMDBCore/Sources/AMDBKit/VersionReplacer.swift`,
  `AMDBCore/Sources/AMDBKit/TitleModel.swift` (`isSeasonInPutio`, `seasonMark`),
  `AMDBCore/Sources/AMDBKit/AppModel.swift` (`completedHashes` if it reads the library).
- Test: `MakeRoomPlannerTests.swift`, `VersionReplacerTests.swift`, `TitleModelTests.swift`.

**Interfaces:**
- Consumes: `LibraryEntry.source` from the port (put.io entries have a put.io source or positive ids; use the port's
  own predicate, e.g. `entry.isPutio`, from `b1fd281`'s "one put.io predicate").

- [ ] **Step 1: Write the failing tests.**
  - **RoomPlanner:** a Jellyfin entry (negative id, source jellyfin) for movie 1 is never a candidate, even with a
    folder chain.
  - **VersionReplacer:**
    - a new put.io movie with an old Plex copy of the same movie → no removals;
    - with an old put.io copy as well → only that one goes.
  - **TitleModel:** a season whose episodes are all on Jellyfin isn't `.inPutio`.

```swift
    @Test func serverCopiesAreNeverReplaced() {
        var plex = entry(-5, parent: 0, RoomFixture.movie(1))
        plex.source = .plex                                       // the port's source field; adapt the case name
        let new = entry(901, parent: 10, RoomFixture.movie(1))
        let removals = VersionReplacer.removals(newEntries: [new], library: [plex, new], folders: RoomFixture.folders)
        #expect(removals.isEmpty)
    }
```

- [ ] **Step 2: Run.** FAIL where it matters.
- [ ] **Step 3: Implement.**
  - Filter `entries` to put.io in `RoomPlanner.candidates` and in `VersionReplacer.removals` (`library` and the old
    copies).
  - In TitleModel, put.io checks use put.io entries only. Play still uses every library.
- [ ] **Step 4: Checks.** Commit "Make Room and Keep one version only touch put.io".

### Task 9: Demo, docs, verification

- [ ] **Step 1: Demo mode.** It keeps working with the ported demo sources: the demo put.io plus any demo media
  servers the port brings. `-demoNoSourcesFile` is added in Task 7.
- [ ] **Step 2: README.** Add a "Media Servers" section with what each type supports, carried over from Chill Player's
  docs/sources notes and adapted.
- [ ] **Step 3: Run everything:**
  - package tests;
  - iOS UI tests, with no new failures against the build 48 list;
  - builds for iOS, tvOS, Catalyst;
  - `scripts/check-no-sources.sh` on both simulator apps.
- [ ] **Step 4: Simulator, demo mode.**
  - Settings shows Media Servers and Sources;
  - without the sources file, no Get;
  - with it, Get is there;
  - Apple TV Settings shows Media Servers.
  - Take screenshots.
- [ ] **Step 5:** Commit "Media Servers: demo, docs". Merge to main only when the user asks.
