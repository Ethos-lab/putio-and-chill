# Get status, one version per title, and longest-unseen make room

Tester feedback on build 48 (2026-11-04), nine points. They fall into four parts. All of it applies to iPhone/iPad and Apple TV.

## A. Make room: longest unseen download goes first (points 1–3)

`RoomPlanner` (AMDBKit/MakeRoom.swift) changes in two ways.

**The unit is the download.** A candidate is what one Get created:
- Walk a video's folder chain below the top-level Movies / TV Series folder, from the top down.
- Under TV Series, skip the layout folders: the folder directly under the root (the show folder), then a folder named
  `Season N` (case-insensitive, `^season\s*\d+$`) directly under it.
- Under Movies, there are no layout folders.
- The first folder after those is the download. With none, the candidate is the video file itself.
- A download is one candidate, whatever it holds: a whole series, several seasons, a movie collection.
- It still isn't a candidate when it holds a busy folder (a running download) or a folder the library knows nothing
  about. Such folders fall back to their own videos, one by one, as today.

**Order: longest unseen first.**
- A candidate's `lastSeen` is the latest of, over all its videos:
  - `WatchProgress.watchedAt`;
  - `WatchProgress.finishedAt`;
  - the watch log's `at` for that file.
- When none is known, `lastSeen` is the download's `addedAt` (its put.io `created_at`).
- Sort ascending by that date (nil last), then by id.
- Watched / unwatched no longer affects the order. `Rules` gains `lastSeen: [Int64: Date]` (file id → date), built by
  `RoomKeeper` from the library and the watch log.

**Kept, as today but at download scale.** Any video in the download that is in progress (≥ 30 s, not watched) keeps
the whole download. Also kept:
- anything on My List;
- the title being got (for a show, the season being got);
- busy folders.

**Confirmation sheet** (iOS `MakeRoomSheet`, tvOS `TVMakeRoomView`).
- Each row's detail is "Last watched <relative date>" or "Never watched · added <date>".
- A download holding several seasons says "Seasons 1–10" (or "3 seasons" when they aren't consecutive) instead of
  "Season N".
- `RoomCandidate` gains `lastSeen: Date?`, `seenAt: Date?` (nil when it was never watched) and `seasons: [Int]`.
- `RoomCandidate.watched` stays for the row, but no longer for ordering.

Nothing is deleted without confirming the list, as today.

## B. Progress and status marks (points 4 and 7)

**Season downloads cover their episodes.**
- `TransferMonitor.latest(tmdbID:season:episode:)` returns, for an episode, the latest of:
  - a transfer for that exact episode;
  - a season transfer (same tmdbID and season, `episode == nil`).
- `TitleModel.action(season:episode:)` then reports `.downloading` for every episode of a season that is downloading.
- A finished season transfer whose pack lacks an episode doesn't make that episode `.failed`. The episode goes back to
  `.get` once the pack is recorded.

**Season progress.**
- `TransferMonitor.season(tmdbID:season:)` returns the running season transfer, if any.
- Both title pages show a line under the season buttons while one runs: "Getting Season 3 · 42% · 5.1 MB/s"
  ("Stalled: no peers" when stalled).
- Picking a season version in Versions closes Versions as today. The line is the feedback.

**One mark design**, `DownloadMark` in App/SharedUI:

| State | Mark | Text |
| --- | --- | --- |
| ready | green `checkmark.circle.fill` (`Theme.good`) | none |
| downloading | orange `clock.fill` | `42% · 5.1 MB/s` (speed omitted when unknown or 0) |
| failed | red `exclamationmark.circle.fill` | none |

`TrackedTransfer` gains `speed: Int64?` (`transfer?.downSpeed`) and `statusText` (the % · speed or stalled text,
shared by every screen).

The mark appears in three places:
- **Episode cards.** tvOS `TVEpisodeCard`: replaces the ring and check corner badge. The card's subtitle says
  "Getting · 42% · 5.1 MB/s". iOS episode row: next to the title; this is about put.io, not the device-download badge,
  which stays.
- **Season buttons** (tvOS pills, iOS season picker):
  - green check when `isSeasonInPutio`;
  - orange clock with % while a season transfer for it runs;
  - with episode transfers only, the clock without a %.
- **Versions list rows:**
  - green check for a release whose info hash is a completed transfer (today's "In put.io" text stays next to it);
  - orange clock with % for a release whose hash matches a running tracked transfer.
  - `VersionsModel` gains `runningHashes` (hash → transfer id), and the screens read the live transfer from the monitor.

## C. Already added (points 5–6)

`TransferMonitor.send` checks before adding:

1. Take the release's hash (`Release.infoHash`).
2. Compare it with tracked transfers, and with put.io's transfer list (`putio.transfers()`, one call per send; on error,
   skip the check).
3. If the same hash is there:
   - **running:** throw `AlreadyAdded.downloading(transferID)`. The monitor starts tracking it if it wasn't (it may come
     from another device), with the target given.
   - **finished:** throw `AlreadyAdded.inPutio`.

**put.io still refuses.**
- `addTransfer` fails with HTTP 400 → read the transfer list once more. If the hash is there, throw
  `AlreadyAdded`; otherwise throw `GetRefused`.
- The folder-retry path only retries on 404/410 (a deleted cached folder), not on 400.

**Messages**, on every screen that sends:
- iOS VersionsSheet, ActionViews, PlayerScreen; tvOS TVVersionsView, TVTitleView, TVPlayer, SeasonQuestion.
- `AlreadyAdded.downloading`: "Already downloading: 42%." Versions stays open and the row shows its clock.
- `AlreadyAdded.inPutio`: "Already in your put.io." The title's Play works.
- `GetRefused`: "put.io refused this version. Try another one."
- Other errors use a new `AppError.userMessage`, which never shows `http(service: …)`. The raw text goes only to the
  debug log.

## D. One version per title (points 8–9)

Setting: `AppSettings.keepOneVersion` (default true). It's a toggle in Smart Get: "Keep one version: getting another
version replaces the one you have", on both platforms.

A pure `VersionReplacer` (AMDBKit) decides. `TransferMonitor` acts.

**Content a target covers:**
- a movie target: that movie;
- an episode target: that episode;
- a season target: every episode of that season.

**When sending (point 9).** With the setting on, before the new transfer is added, running tracked transfers are
cancelled when the new target covers everything they cover:
- same movie;
- same episode;
- a season target cancels running transfers for that season or its episodes.

Cancelling an episode target never cancels a running season transfer.
- Cancel with `putio.cancelTransfers`. If put.io left a partial file or folder (`fileId`, or a `findSaved` hit), it is
  deleted.
- This runs only after the space check and the already-added check pass, so a refused Get cancels nothing.

**After the new one is ready (point 8).** When a transfer settles `.ready` (after `DownloadCheck`), with the setting on:
1. The new video ids are the transfer's recorded file or pack episodes.
2. Old copies are library entries with the same content key (movie tmdbID, or tmdbID + season + episode), excluding the
   new ids.
3. For each old copy:
   - **Watch state moves.** If the old copy has a later `watchedAt`, its position is copied to the new file:
     `LibraryIndex` sets the position and marks it pending, so it is sent to put.io's start_from. Its watched state
     (`finishedAt`) is copied too.
   - **What is deleted:**
     - when every library video in the old copy's download is replaced by the new transfer (the same content keys),
       the whole download (unit from part A);
     - otherwise only the old video file.
   - A file that is playing now (`PlaybackSession` current file id) is skipped.
4. Delete with `putio.deleteFiles` (put.io's Trash), then `library.forget`. One toast/notice: "Replaced the old version.
   It's in put.io's Trash."
5. Deletion errors are swallowed and logged. The new download still counts as ready.

## Testing

- **`RoomPlannerTests`:**
  - download grouping (series pack is one candidate; `Season N` and show folders are skipped; a loose file is its own
    candidate);
  - ordering by `lastSeen` with `addedAt` fallback;
  - an in-progress episode keeps the whole pack;
  - a busy folder falls back to videos.
- **`TransferMonitorTests`:**
  - a season transfer shows for its episodes;
  - already added: running, finished, a 400 with the hash present, a 400 without it;
  - no 400 folder retry;
  - running transfers cancelled by the coverage rule;
  - replacement after ready: whole download vs single file, playing file skipped, position moved, setting off does
    nothing.
- **`VersionReplacerTests`:** coverage and old-copy selection.
- **`AppSettings`:** `keepOneVersion` decodes, default true.
- **Messages:** `AppError.userMessage` never contains "http(".
- **UI:** the existing UI tests keep passing. Demo mode shows a downloading season with clocks.
- **Builds:** iOS, tvOS, Catalyst. Simulator check in demo mode, with no Get on the user's account.
