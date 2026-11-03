# Get says why, and offers the season — design

2026-11-02. Putio & Chill, iOS and tvOS.

## Problem

Getting one episode of an older show often fails without a useful answer:

1. An episode search keeps only releases named for that episode (`ReleaseRelevance.matches`, EZTV's own filter), so a
   healthy season pack is never seen. Smart Get returns `.noMatch` and the Versions list says "No versions found".
2. Smart Get takes any release with at least one seeder, so a 1-seeder episode wins over a 300-seeder pack and may
   never finish.
3. A pack sent for an episode target would play the wrong file: `TransferMonitor` matches a pack's files to episodes
   only when the target has no episode; otherwise it takes the first playable video and records it as that episode.
4. `.noMatch` carries no reason. When every source failed (a blocked network), callers say "No good version found".
5. Some callers drop the send error: the iOS episode list (`ActionViews` episode `get()`), both tvOS Get paths
   (`TVTitleView`), and the Siri intent's generic "put.io didn't accept" text.

## Decisions (from the user)

- The app never switches to a season pack by itself. It asks each time ("Ask me each time").
- No Where to Watch, no Letterboxd (unrelated, standing decisions).

## Design

### 1. Smart Get result says why (AMDBKit `Watching.swift`, `AppModel.smartGet`)

`SmartGetResult` becomes:

```swift
public enum SmartGetResult: Sendable, Equatable {
    case sent(Release)
    case noMatch(NoMatchReason)
    case seasonOffer(SeasonOffer)          // episode only: weak or missing, the pack is better
    case failed(AppError)
}

public enum NoMatchReason: Sendable, Equatable {
    case sourcesDidNotAnswer([String])     // every source failed
    case nothingFound                      // sources answered, no releases
    case noneUsable(found: Int, dead: Int, tooBig: Int, fake: Int)
}

public struct SeasonOffer: Sendable, Equatable {
    public let pack: Release
    public let episode: Release?           // the weak episode version, nil when there is none
    public let season: Int, episodeNumber: Int
}
```

`NoMatchReason.message` gives the sentence every caller shows, e.g. "No sources answered (knaben, eztv). Check your
connection or VPN." / "Found 3 versions of S02E05; none has seeders." Some sources failing while others answered is
mentioned only when nothing usable came back ("…and apibay didn't answer.").

`SmartPicker` gains a pure `explain(_ releases:, rule:)` that counts why releases were left out (dead, over the size
cap, disc image, fake/known bad), so the reason is testable without the network.

### 2. Season pack check for episodes (`AppModel.smartGet`)

For an `.episode` query, after the episode pick:

- **Weak** = no usable episode release, or the best one has fewer than 5 seeders.
- Only when weak, search `.season(imdbID:title:season:)` and pick from it with the Smart Get rule, the size cap
  multiplied by the season's episode count (passed in by the caller from TMDB; when unknown, packs have no cap).
- Offer the pack when there is no usable episode, or when the pack has at least 3× the episode's seeders.
- A missing-or-weak episode with no better pack: send the weak episode (it exists) or return `.noMatch` with the
  reason, which also says "No usable season pack either."

`smartGet` gains `seasonEpisodes: Int?` so callers pass TMDB's count. Nothing is sent when the result is
`.seasonOffer`; the caller asks.

### 3. Asking (iOS title page and episode list, tvOS title and episode rows)

A confirmation dialog:

- Missing: "Episode 1 isn't available. Download all of Season 1 instead? (12.4 GB · 180 seeders)"
- Weak: "Episode 1 has only 2 seeders and may not finish. Download all of Season 1 instead? (12.4 GB · 180 seeders)"

Buttons: **Download Season 1**, **Download Episode Anyway** (weak case only), **Choose Version** (opens Versions),
Cancel. Choosing the season calls a new `AppModel.send(_ release:, target:)` (the send half of `smartGet`, with the
same make-room handling) with the **episode's** target, so Continue Watching and next-up find the transfer by episode.

Next-up in the player doesn't ask: a weak episode is sent as before, and a missing one says the season pack is
available ("Episode 6 isn't available on its own. Season 2 is: get it from the show's page."). The question is asked
from one place on iOS (MainView, through `Router.seasonQuestion`), not from every episode row.

### 4. A pack sent for one episode plays that episode (`TransferMonitor`)

When a finished transfer's target is TV with a season (episode or not), and the item is a folder of videos,
`EpisodeNumbering.packEpisodes` matches them all and records them. Play opens the target episode's file. If the
target episode isn't in the pack, the transfer ends with a message: "Season 1 finished, but episode 1 wasn't in it.
The other episodes are in your library." A single-file transfer behaves as today.

### 5. Every caller shows the reason and the send error

- iOS title `get()`: `.noMatch(reason)` → a toast with `reason.message`, then Versions.
- iOS episode list `get()`: same, and `.failed` shows the error (today it is dropped).
- tvOS title and episode rows: `message = reason.message` / the error text, then Versions.
- Player next-up: `reason.message` instead of "No good version found automatically."; `.failed` shows the error.
- Siri: `reason.message`; `.failed` says what put.io said.

### 6. Versions list for an episode shows the season too

`VersionsModel` for an `.episode` query also streams the `.season` query; its releases appear under a
**Whole season** heading after the episode's, on iOS and tvOS. Sending one uses the episode's target (so 4 applies).
The empty state says "No versions of this episode" only when the season section is empty too.

## Testing

Package tests (Swift Testing, AMDBCoreTests / AMDBKitTests, existing fakes for the searcher and put.io):

- `explain` counts dead / too big / disc image / known bad.
- Smart Get: all sources failed → `.sourcesDidNotAnswer`; nothing → `.nothingFound`; only dead → `.noneUsable`.
- Episode missing + healthy pack → `.seasonOffer(episode: nil)`; episode with 2 seeders + pack 3× → offer with the
  episode; episode with 2 seeders + pack 4 seeders → sends the episode; healthy episode → no season search.
- Pack size cap scales by episode count; unknown count → no cap.
- `TransferMonitor`: a pack finished for S01E03 records every episode and its playable file is E03; a pack without
  E03 ends with the message and still records the rest.

UI tests (demo mode fakes): iOS episode Get shows the season question and "Download Season 1" sends it; tvOS
`TVTitleShortcut`-style test for the tvOS dialog if the fakes allow, else a compile check.

## Out of scope

Silent failures outside Get and download (playback, library sync, IMDb, subtitles) — a separate review afterwards.
