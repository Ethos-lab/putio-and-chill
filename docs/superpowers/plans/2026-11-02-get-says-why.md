# Get says why, and offers the season — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One-tap Get never fails without saying why, and for a missing or weak episode it asks whether to download the
season pack instead.

**Architecture:** The decision lives in AMDBKit (`Watching.swift`: picker, reasons, season rule; `AppModel.smartGet`:
episode search, then season search when weak). `TransferMonitor` plays the asked episode from a pack. iOS and tvOS
callers show the reason (as a note at the top of the Versions list) and ask about the season with one shared dialog per
platform.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing (`swift test` in `AMDBCore`), XCUITest, xcodegen.

Spec: `docs/superpowers/specs/2026-11-02-get-says-why-design.md`.

## Global Constraints

- The app never switches to a season pack by itself: it asks each time (user decision).
- Weak episode = no usable episode release, or the best one has fewer than **5** seeders.
- Offer the pack when there's no usable episode, or the pack has at least **3×** the episode's seeders.
- Pack size cap = Smart Get's per-file cap × the season's episode count from TMDB; unknown count → no cap.
- A pack sent for an episode keeps the **episode's** `TransferTarget`.
- Dialog copy: "Episode 1 isn't available. Download all of Season 1 instead?" / "Episode 1 has only 2 seeders and may
  not finish. Download all of Season 1 instead?", detail "12.4 GB · 180 seeders"; buttons "Download Season 1",
  "Download Episode Anyway" (weak case only), "Choose Version", Cancel.
- Pack finished without the episode: "Season 1 finished, but episode 1 wasn't in it. The other episodes are in your
  library."
- Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. No push or upload without asking.

---

### Task 1: Reasons and the season rule (AMDBKit `Watching.swift`)

**Files:** Modify `AMDBCore/Sources/AMDBKit/Watching.swift`; Test `AMDBCore/Tests/AMDBKitTests/WatchingTests.swift`.

**Produces:**
- `SmartPicker.Leftovers { dead, tooBig, notStreamable, fakes }` and `SmartPicker.leftovers(_:rule:) -> Leftovers`.
- `SmartPicker.pickChecked(...) -> (release: Release?, rejected: Int)` (rejected = candidates the check refused).
- `NoMatchReason { subject, found, leftovers, unanswered, seasonChecked; message }`.
- `SeasonOffer { pack, episode: Release?, season, episodeNumber; title, detail }`.
- `SeasonFallback.weakSeeders = 5`, `packMultiple = 3`, `isWeak(_:)`, `prefersPack(_:over:)`, `packRule(_:episodes:)`.
- `SmartGetResult { sent, noMatch(NoMatchReason), seasonOffer(SeasonOffer), failed(AppError) }`.

- [ ] Tests: leftovers counts dead / over cap / disc image; `message` for nothing found, sources failed, none usable
      ("Found 3 versions of S02E05, but none can be used: 2 have no seeders, 1 is over your 10 GB limit."),
      season checked ("No season pack either."); `prefersPack` 3× rule; `packRule` scaling and nil count.
- [ ] Run `swift test --filter SmartPicker` → fails to compile. Implement. Run → pass.

### Task 2: Smart Get searches the season when the episode is weak (`AppModel.smartGet`)

**Files:** Modify `AMDBCore/Sources/AMDBKit/AppModel.swift:396-417`; Tests in `WatchingTests.swift`
(`SmartGetFlowTests`), `FakeDownloadTests.swift:136-141` (new `pickChecked` shape); add `FakeQuerySearcher` to
`Tests/AMDBKitTests/Support/Fakes.swift`.

**Produces:** `smartGet(_ query:, target:, seasonEpisodes: Int? = nil) async -> SmartGetResult`;
`send(_ release:, target:) async -> SmartGetResult` (the send half, used after "Download Season").

- [ ] Tests: movie with only dead → `.noMatch` with `found == 1`; failures only → message names the sources; episode
      missing + healthy pack → `.seasonOffer(episode: nil)` and nothing sent; episode 2 seeders + pack 9 → offer with
      the episode; episode 2 + pack 4 → sends the episode; healthy episode (50) → the searcher is never asked for the
      season; episode missing + no pack → `.noMatch` with `seasonChecked`.
- [ ] Implement, run `swift test --filter "SmartGet|FakeDownload"` → pass.

### Task 3: A pack sent for one episode plays that episode (`TransferMonitor`)

**Files:** Modify `AMDBCore/Sources/AMDBKit/TransferMonitor.swift:308-330`; Test
`AMDBCore/Tests/AMDBKitTests/SeasonPackTests.swift`.

- [ ] Tests: pack (E01–E03) finished for target S01E03 → `playableFile.id == 603`, all three recorded; pack without
      E04 for target S01E04 → phase `.failed` with the message, E01–E03 still recorded; a single-episode folder keeps
      today's behaviour (existing tests).
- [ ] Implement: match pack files whenever the target has a season; with an episode target and more than one matched
      file, play the asked one or report the message; with one or none, unchanged.
- [ ] `swift test` (whole package) → pass. Commit Tasks 1–3.

### Task 4: Versions list shows the whole season for an episode (`VersionsModel`, both sheets)

**Files:** Modify `AMDBCore/Sources/AMDBKit/VersionsModel.swift`, `App/iOS/Versions/VersionsSheet.swift`,
`App/tvOS/TVVersionsView.swift`, `App/iOS/Router.swift` (`VersionsRequest.note`), `App/tvOS/TVRouter.swift`
(`TVVersionsRequest.note`); Test `AMDBCore/Tests/AMDBKitTests/VersionsModelTests.swift`.

**Produces:** `VersionsModel.seasonRows`, `seasonQuery`; `VersionsRequest(query:target:playNow:note:)`,
`TVVersionsRequest(query:target:playNow:note:)` with `note: String? = nil`.

- [ ] Test: an episode query streams the season too and `seasonRows` holds its releases; a movie query has none.
- [ ] Implement; sheets show the note at the top, "Whole season" rows after the episode's, empty state only when both
      are empty. Run `swift test --filter Versions` → pass.

### Task 5: iOS callers

**Files:** `App/iOS/Title/ActionViews.swift` (PrimaryActions, EpisodeActionButton), new
`App/iOS/Title/SeasonOfferDialog.swift`, `App/iOS/Player/PlayerScreen.swift`, `App/iOS/System/AMDBIntents.swift`,
`AMDBCore/Sources/AMDBKit/TitleModel.swift` (`episodeCount(season:)`).

- [ ] `SeasonOfferDialog` view modifier: `.seasonOffer($offer, target:, onChoose:)` → confirmation dialog; "Download
      Season N" calls `app.send(offer.pack, target:)`, handles make-room and errors (Versions with the note).
- [ ] PrimaryActions / EpisodeActionButton: `.noMatch(reason)` → Versions with `note: reason.message`; `.failed` →
      Versions with the error (drop the unused `smartError`); `.seasonOffer` → the dialog.
- [ ] Next-up: `reason.message`; offer → "Episode 6 isn't available on its own. Season 2 is; get it from the show's
      page."; `.failed` → the error. Siri: `reason.message`, the error text.
- [ ] UI test `WatchingUITests.testMissingEpisodeOffersTheSeason` (demo searcher returns no episode, a pack for the
      season) → dialog shows, "Download Season 1" sends.

### Task 6: tvOS callers

**Files:** `App/tvOS/TVTitleView.swift` (TVTitleActions.get, TVEpisodes.get), `App/tvOS/TVPlayer.swift`.

- [ ] Same mapping with `.confirmationDialog` on tvOS; next-up keeps the reason and passes it as the Versions note.
- [ ] Build for tvOS, run the tvOS UI tests that cover Get.

### Task 7: Verify and ship-ready

- [ ] `swift test`; iOS build + Watching/Surprise/NextUp UI tests; tvOS and Catalyst builds; clean derived data.
- [ ] Commit. Ask before a TestFlight upload or push.
