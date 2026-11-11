# Credits detection and your rating: implementation plan (build 55)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or
> superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Credits start where they really start, from the server, the file's chapters, or learned timing, before
falling back to a better estimate. Each profile can rate what it watched, 1 to 10, with a link to IMDb.

**Architecture:**
- Pure logic goes in AMDBKit, test-first, with Swift Testing: the `Credits` resolver, `CreditsMemory`, `TitleRatings`
  and the profile file field.
- Sources gain one optional call, `MediaSource.creditsStart(for:)`.
- The players (iOS `PlayerScreen` / `PlayerEngine`, tvOS `TVPlayer`) gather hints and ask the resolver.
- Rating UI is SwiftUI: a sheet on iOS, iPad and Mac; a full-screen card on tvOS.

**Tech stack:** Swift 6, SwiftUI, Swift Testing (AMDBCore package), XCUITest, Xcode 27.2, xcodegen, AetherEngine 7.44.0
(remote SPM; `mediaChapters: [ChapterInfo]`).

Spec: `docs/superpowers/specs/2026-11-11-credits-and-ratings-design.md`. It is binding; read it.

## Global Constraints

- Branch `build-55` in `/Volumes/Dev/Projects/chill-ipad` (`~/Downloads/chill-ipad` is a symlink to it). Commit after
  each task. Messages in the repo's style, e.g. "Credits: …", "Ratings: …", each ending with
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never push.
- App Store rules from the spec:
  - official APIs only;
  - never sign in to, scrape or write to IMDb;
  - "Rate on IMDb" is a plain `https://www.imdb.com/title/<tt>/` link, with no IMDb logo.
- Plausibility for server, chapter and learned starts: between 50% of the running time and 5 s before the end.
  Watched uses a found start only at or after 80% of the running time.
- Chapters: "ending" and "outro" match only as the whole chapter name (optionally after "the"). An episode's unnamed
  last chapter counts only when it lasts at most 180 s; a movie's at most min(480 s, 12%).
- Episode estimate: `min(90, max(30, duration * 0.035))`. Movie estimate unchanged: `min(60, max(20, duration * 0.025))`.
- Learned:
  - samples are taken only between 10 s and min(5% of the running time, 150 s) before the end; older samples outside
    that are ignored when read;
  - the store keeps the last 6 per show;
  - the median is used from 2 samples, and a learned length over 180 s is never used.
- Ratings:
  - top-level key `ratings`, entry `{ "v": Int 1...10 or null, "at": date }`; `at` is the file's ISO 8601 date to the
    millisecond, as for `seen`, and reading also accepts milliseconds since 1970 as a number;
  - keys from `TitleMarks.key`;
  - newest `at` wins, and null wins a tie;
  - unreadable entries are preserved, as `unreadSeen` does for `seen`.
- Personal setting `askForRating: Bool`, default `true`, in `PersonalSettings` (Profile.swift). It decodes leniently,
  like `autoPlayNextEpisode`.
- Build:
  - `cd /Volumes/Dev/Projects/chill-ipad && xcodegen generate -q`, then
    `xcodebuild build -project AMDB.xcodeproj -scheme AMDB -destination 'generic/platform=iOS Simulator' -derivedDataPath /Volumes/Dev/DerivedData/b55 ARCHS=arm64 ONLY_ACTIVE_ARCH=YES`.
  - Use `-scheme AMDBTV` with `'generic/platform=tvOS Simulator'` for tvOS. It must be arm64: libdovi has no x86_64
    simulator slice.
  - `cd AMDBCore && swift test` must pass. `PlexSourceTests.aPlainHttpAddressIsReverifiedOnceTheCheckIsOld` is a
    known timing flake; re-run it alone if it is the only failure.
- Simulators and UI tests, only these, selected by UDID:
  - "iPhone 17" `01C1F2F7-EECF-4907-AD64-69C9FD5436B2`
  - "Apple TV 4K (3rd generation)" `1D528D0A-0363-4970-9F2C-247BA1BA4F14`
  - Run with `-parallel-testing-enabled NO` and the same `-derivedDataPath`/ARCHS.
  - NEVER the iPhone 17 Pro Max simulator, which holds the user's real data.
  - Never Device MCP's default device: real iPhones are paired.
  - Shut simulators down after.
- Demo mode only. Never sign in to put.io, never tap Get or Download, never print or commit secrets.
  `Config/Secrets.xcconfig` is gitignored.
- Copy rules: plain words, sentence case, no "IMDb" logos or colours on the rating card.

---

### Task 1: Credits resolver, estimate and watched threshold (AMDBKit)

**Files:**
- Create: `AMDBCore/Sources/AMDBKit/Credits.swift`
- Modify:
  - `AMDBCore/Sources/AMDBKit/NextUp.swift`: `creditsLength` gains `isEpisode: Bool = false`.
  - `AMDBCore/Sources/AMDBKit/Watched.swift`: `threshold(duration:creditsStart:)` and
    `isReached(position:duration:creditsStart:)`, with `creditsStart: Double? = nil` defaults so the existing callers
    still compile.
  - `AMDBCore/Sources/AMDBKit/PlaybackSession.swift`: `public var creditsStart: Double?`, used in `save` and
    `markWatched`.
- Test: `AMDBCore/Tests/AMDBKitTests/CreditsTests.swift`; extend `WatchedTests.swift` and `PlaybackSessionTests.swift`.

**Interfaces produced:**
```swift
public struct ChapterMark: Sendable, Equatable { public let name: String; public let start: Double; public let duration: Double }
public struct CreditsHints: Sendable, Equatable {
    public var serverStart: Double?; public var chapters: [ChapterMark]; public var learnedLength: Double?; public var isEpisode: Bool
}
public struct CreditsStart: Sendable, Equatable { public enum Source: Sendable { case server, chapter, learned, estimate }
    public let seconds: Double; public let source: Source }
public enum Credits {
    public static func start(duration: Double, hints: CreditsHints) -> CreditsStart?   // nil when duration isn't usable
    public static func chapterStart(_ chapters: [ChapterMark], duration: Double) -> Double?
    public static func isPlausible(_ start: Double, duration: Double) -> Bool
}
```
- `Watched.threshold(duration:creditsStart:)` uses the start only when it is plausible.
- The estimate source never lowers the threshold. The player passes `creditsStart` only for
  `.server`/`.chapter`/`.learned`.

**Tests, written first:**
- `server` wins over chapters and learned; an implausible server start (40% of duration, or 2 s before the end) falls
  through to the next layer.
- Chapters:
  - named "End Credits" → its start;
  - "Générique de fin" → match;
  - "Opening Credits" → no match;
  - "CRÉDITOS" → match (case and diacritics ignored).
- Short last chapter:
  - 6 uneven chapters, last starts at 90% and lasts 4 min of a 50-min video → match;
  - evenly spaced 5-min chapters → nil;
  - only 3 chapters → nil.
- `learned` 75 s on a 45-min episode → start = duration − 75.
- Estimate: episode 1500 s → 52.5 s length; episode 3000 s → 90; episode 600 s → 30; movie 7200 s → 60 (unchanged).
- `Watched`: a 7200 s movie with a chapter start at 6480 → watched at 6500. Without a start the threshold is unchanged.

- [ ] Write the failing tests and run `swift test --filter Credits` (expect a compile failure).
- [ ] Implement. Match chapter names by folding with `.caseInsensitive, .diacriticInsensitive`.
- [ ] Run the full `swift test` (pass), then commit "Credits: one resolver from the server, chapters, learned timing or a better estimate".

### Task 2: Server markers (Plex, Jellyfin)

**Files:**
- Modify:
  - `AMDBCore/Sources/AMDBCore/Plex/PlexClient.swift`: `metadata(ratingKey:includeMarkers:)`, or a sibling
    `markers(ratingKey:)`.
  - `AMDBCore/Sources/AMDBCore/Plex/PlexModels.swift`: decode `Marker`
    `[{type, startTimeOffset, endTimeOffset, final}]`.
  - `AMDBCore/Sources/AMDBCore/Jellyfin/JellyfinClient.swift`: `mediaSegments(itemID:types:)` → `GET MediaSegments/{id}`
    with `includeSegmentTypes=Outro`. A 404 returns `[]`.
  - `AMDBCore/Sources/AMDBKit/MediaServers/MediaSource.swift`: add
    `func creditsStart(for entry: LibraryEntry) async -> Double?` to the protocol, with a default `nil` in the
    extension.
  - `PlexSource.swift` and `JellyfinSource.swift`: implement it, copying the `subtitles(for:)` per-item fetch pattern.
    Any error → nil.
- Test: extend `PlexPlaybackTests.swift`/`SourcePlaybackTests.swift` (or new `CreditsMarkerTests.swift`) with the
  existing fake-HTTP pattern those tests use.

**Rules:**
- Plex: credits markers only. Prefer `final == true` (Plex sends `final="1"` or `true`), else the latest start.
  `startTimeOffset` is ms → seconds.
- Jellyfin: `Type == "Outro"`, latest `StartTicks / 10_000_000`.

**Tests:**
- Plex: two credits markers, one final → the final one's start.
- Plex: no final → the later one.
- Plex: an intro marker only → nil.
- Jellyfin: an Outro at 2_400_0000000 ticks → 2400.
- Jellyfin: 404 → nil.
- Jellyfin: a network error → nil.
- put.io/WebDAV sources → nil (the default).

- [ ] Write the failing tests, implement, run `swift test`, then commit "Credits: Plex markers and Jellyfin media segments".

### Task 3: Learned credits per show (CreditsMemory)

**Files:**
- Create: `AMDBCore/Sources/AMDBKit/CreditsMemory.swift`.
- Test: `AMDBCore/Tests/AMDBKitTests/CreditsMemoryTests.swift`.

**Interface:**
```swift
@MainActor public final class CreditsMemory {
    public init(store: LocalStore)                   // persisted under one key, e.g. "creditsMemory"
    public func learnedLength(showTMDBID: Int) -> Double?   // median of the last ≤6 samples once there are ≥2
    public func record(showTMDBID: Int, position: Double, duration: Double)  // ignores samples outside the window (spec)
}
```
- Find how `LocalStore` persists Codable values; mirror an existing small store such as the one used for hidden cards
  or settings.
- `LibraryIndex` or `AppModel` owns one instance: `app.creditsMemory`.

**Tests:**
- One sample → nil.
- Two samples, 80 and 90 → 85.
- Seven samples → only the last 6 count.
- A sample 5 s before the end is ignored.
- A sample 20 min before the end of a 45-min episode is ignored (window = min(5%, 150 s)).
- The value survives a new instance on the same store.

- [ ] Write the failing tests, implement, run `swift test`, then commit "Credits: learn where each show's credits start".

### Task 4: iOS, iPad and Mac player wiring

**Files:**
- Modify:
  - `App/PlayerCore/PlayerEngine.swift`: `@Published var chapters: [ChapterMark]`, reset in `switchTo`.
  - `App/PlayerCore/AetherBackend.swift`: in `attach(to:)`, beside the `player.$duration` sink, map `mediaChapters`
    (`ChapterInfo{name,startSeconds,durationSeconds}`) to `ChapterMark`.
  - `App/PlayerCore/AVPlayerBackend.swift`: for non-HLS URLs only (path not ending in `.m3u8`), load
    `asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: Locale.preferredLanguages)`. Map each group's
    title (`AVMetadataItem` commonKey `.commonKeyTitle`) and time range to `ChapterMark`. Errors → `[]`.
  - `App/iOS/Player/PlayerScreen.swift`:
    - At start, fetch `serverStart` from the coordinator's `source` (`creditsStart(for:)`), plus learned from
      `app.creditsMemory` when it is an episode (the request has season and episode, or the played title is a show).
    - Keep `creditsHints`, and compute `Credits.start` each tick from `engine.duration` (cheap).
    - `updateNextUpCard`: `inCredits = position >= start.seconds` instead of `remaining <= creditsLength`.
    - Set `session.creditsStart` when the source is not `.estimate`.
    - Learning: in `playNext()` when the card was hidden or the position is before `start.seconds`, and on close in
      `finish()`, call `app.creditsMemory.record(...)` for episodes. Never from "Watch Credits".
  - `App/SharedUI/DemoMode.swift`: `-demoCreditsAt <seconds>` → the demo source's `serverStart`.
- Test: `App/UITests/NextUpUITests.swift`. Add tests using the existing pattern (`-demo -demoScreen player-episode`;
  the demo stream resumes at 1745 s):
  - `-demoCreditsAt 1760`: the "Next episode, S2 E5" button is NOT there at first, then appears after the stream
    passes 1760.
  - `-demoCreditsAt 1700`: it is there at once.
  - The existing tests still pass.

- [ ] Write the UI tests and run them on iPhone 17 (they fail).
- [ ] Implement, then build iOS and Mac Catalyst
  (`-destination 'platform=macOS,variant=Mac Catalyst' CODE_SIGNING_ALLOWED=NO`).
- [ ] Run NextUpUITests, UpNextUITests, BuiltInPlayerUITests and PlayerUITests (pass).
- [ ] Commit "Credits: the Next Episode card comes when the credits really start (iPhone, iPad, Mac)".

### Task 5: Apple TV player wiring

**Files:**
- Modify: `App/tvOS/TVPlayer.swift`:
  - `TVPlaybackCoordinator`: fetch `serverStart` from `source`; learned from `app.creditsMemory`; chapters from the
    built-in engine's `mediaChapters` when that player is used, else from `AVAsset` chapter groups for non-HLS.
    Extract a small shared helper in `App/PlayerCore` if both platforms compile it; check project.yml's target sources.
  - `updateNextOffer(at:)`: use `Credits.start` instead of `creditsLength`.
  - Set the session's `creditsStart`.
  - Learning: on `playNext()` before the start, and on `close()`.
- Test: `App/TVUITests/TVNextUpUITests.swift`. Add the same two `-demoCreditsAt` tests as Task 4, with the tvOS wording
  of the Next action (read the existing test).

- [ ] Write the failing UI tests, implement, build tvOS.
- [ ] Run TVNextUpUITests, TVUpNextUITests and TVBuiltInPlayerUITests on the Apple TV simulator (pass).
- [ ] Commit "Credits: Apple TV offers the next episode when the credits really start".

### Task 6: Ratings model, profile file, settings, IMDb links (AMDBKit/AMDBCore)

**Files:**
- Create: `AMDBCore/Sources/AMDBKit/TitleRatings.swift`
  - `public struct TitleRating: Codable, Sendable, Equatable { public var value: Int?; public var at: Date }`
  - `enum TitleRatings { static func merged(_ a: [String: TitleRating], _ b: [String: TitleRating]) -> [String: TitleRating] }`
    with the newest-wins and null-wins-ties rules.
- Modify:
  - `Profiles/Profile.swift`:
    - `ProfileWatchState.ratings: [String: TitleRating]`, or a top-level `Profile.ratings`; follow where `titles`
      (`seen`) lives.
    - `Profile.unreadRatings`, as `unreadSeen` does.
    - `PersonalSettings.askForRating = true`, with lenient decoding.
  - `Profiles/ProfileFile.swift`: the `ratings` coding key; encoding as ms dates, `"v"`/`"at"`; lenient decoding;
    preserving unread entries.
  - `Profile.merged` merges ratings.
  - `AppModel+Profiles.swift`: capture/apply the ratings like `seen`.
  - `AppModel` (or an extension file `AppModel+Ratings.swift`):
    - `rating(for key: String) -> Int?`
    - `imdbHistoryRating(for item: CatalogItem) -> Int?`, from `watchHistory.imdb`
    - `rate(key: String, value: Int?, now: Date)`, which saves the profile like other personal changes
    - `shouldAskToRate(key:) -> Bool`, covering the setting, an existing rating, and the device-local "asked" set per
      profile id (LocalStore)
    - `markAsked(key:)`
  - `AMDBCore/Sources/AMDBCore/Catalog/CatalogClient.swift`: `episodeIMDbID(tvID:season:episode:) async throws -> String?`
    → `tv/{id}/season/{s}/episode/{e}/external_ids` (`imdb_id`).
  - Add `IMDbLink.titleURL(_ tt: String) -> URL` → `https://www.imdb.com/title/<tt>/`, accepting only `^tt\d+$`.
- Tests: extend `ProfileFileTests.swift`, `ProfileWatchStateTests.swift`/`TitleMarksTests.swift`, and the settings
  tests; add `TitleRatingsTests.swift`.
  - The round trip keeps ratings, including null.
  - A file without `ratings` decodes.
  - A malformed entry survives a save.
  - Merge: newest wins; a tie goes to null.
  - Another profile's ratings never mix in.
  - `shouldAskToRate` is false when the setting is off, when already rated, and when already asked.
  - `titleURL("tt0816692")` gives the URL; "javascript:" → nil.
  - Catalog: decodes `external_ids` with a fixture.

- [ ] Write the failing tests, implement, run `swift test`, then commit "Ratings: each profile keeps its own 1–10 ratings".

### Task 7: Rating UI on iPhone, iPad and Mac

**Files:**
- Create: `App/iOS/Rating/RatingCard.swift`, a sheet.
  - Title line: a movie title, or show · "S2 E4" · episode name.
  - "How was it?"
  - Ten round buttons 1–10 with a star glyph, each 44 pt minimum. Accessibility label "Rate 8 out of 10"; the
    selected one shows as filled.
  - "Save" (disabled until picked), "Not now".
  - "Rate on IMDb": saves, then `openURL(IMDbLink.titleURL(tt))`. For an episode, the id comes from
    `episodeIMDbID`, falling back to the show's `imdbID`. Hidden when there is no id.
  - A footer line: "You can turn this off in Settings."
- Modify:
  - `App/iOS/Player/PlayerScreen.swift`: on close, if the session reached watched in this play and
    `app.shouldAskToRate(key)`, set `router.ratingPrompt = RatingPrompt(...)` in the dismiss completion.
    With autoplay, keep only the last finished title.
  - `Router`/`MainView`: present the sheet.
  - `TitleView` / `HeroCarousel.MetaLine`: "★ 8 Your rating" chip, or "Rate" when watched and unrated, or
    "★ 8 on IMDb" read-only from the history. The first two open the card.
  - `EpisodeList.EpisodeRow.meta`: "★ 8" before the IMDb score.
  - `SettingsView`: an "Ask for a rating after watching" toggle in the playback section, bound to the personal
    setting (it autosaves like the others).
  - `DemoMode`: `-demoRatings` seeds one rated movie for screenshots, if useful.
- Test: `App/UITests/RatingUITests.swift`.
  - `-demo -demoScreen player-episode` (position in the credits, so watched), close the player → "How was it?"
    appears → tap "Rate 8 out of 10" → Save → open Severance → episode S2 E4 row shows "★ 8".
  - With the setting off: no card.
  - "Not now": no card on the next close of the same episode.
  - Take screenshots for the review.

- [ ] Write the failing UI tests, implement, build iOS and Mac.
- [ ] Run RatingUITests, SettingsRoundTripUITests, NextUpUITests and ProfilesUITests (pass).
- [ ] Commit "Ratings: rate what you watched (iPhone, iPad, Mac)".

### Task 8: Rating UI on Apple TV

**Files:**
- Create: `App/tvOS/TVRatingCard.swift`, a full-screen card.
  - Title, "How was it?".
  - A focusable row 1–10, focus starting on 7. Accessibility labels as on iOS.
  - "Not now". Menu/back = Not now.
  - No IMDb button. Footer: "You can turn this off in Settings."
- Modify:
  - `TVPlayer.swift`: on `close()`, with the same rule as iOS.
  - `TVRootView`/`TVRouter`: present the card.
  - `TVTitleView` header `TVMetaLine extra`: "Your rating 8/10".
  - Episode `subtitle`: "Rated 8".
  - TV Settings playback section: the "Ask for a rating after watching" toggle.
- Test: `App/TVUITests/TVRatingUITests.swift`. Same flow as Task 7, using remote presses
  (`XCUIRemote.shared.press(.menu)` to close the player, `.right`/`.select` to rate).

- [ ] Write the failing UI test, implement, build tvOS.
- [ ] Run TVRatingUITests, TVSettingsPickerUITests and TVNextUpUITests (pass).
- [ ] Commit "Ratings: rate what you watched on Apple TV".

### Task 9 (controller): build 55

- Write `docs/testflight/55.txt`.
- Bump `CURRENT_PROJECT_VERSION` to 55.
- Final whole-branch review, merge to main, run the full check, upload. Upload only: no review submission, no push.
