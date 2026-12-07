# Build 59: Skip Intro and Go to Time

User request (2026-12-07): "skipping intros in TV series", "jumping to a specific time instead of fast forwarding".
User decisions: Skip Intro button plus an optional "Skip intros automatically" setting (off by default); intro times
from servers + the file + TheIntroDB; Go to Time by typing a time. (Also in build 59, already done: Apple TV
Subtitles panel lag fix, IMDb stats and 15-minute sync.)

## Global constraints

- Swift 6, SwiftUI + UIKit; logic in AMDBCore (clients) and AMDBKit (models), tested with Swift Testing in
  AMDBCore/Tests/AMDBKitTests (`cd AMDBCore && swift test`).
- Never skip story: an intro range that looks wrong is dropped (late or nothing is better than skipping story).
- Only TV episodes with a match (show TMDB id, season, episode). Movies never get Skip Intro.
- TheIntroDB is read only, client side, one lookup per episode as it plays (never a library scan). No API key.
  Endpoint: `GET https://api.theintrodb.org/v4/media?tmdb_id={showTMDBID}&season={s}&episode={e}&duration_ms={ms}`
  (`duration_ms` only when known). Response: `{ "intro": [ { "start_ms": Int?, "end_ms": Int? } ], ... }`.
  404 (any `code`) = no intro known. 429 or other errors = unknown (not cached). Credit it in the open source /
  acknowledgements list: "Intro times: TheIntroDB (theintrodb.org), community data, used read-only."
- Copy rules: no "torrent" anywhere; plain words; button text exactly "Skip Intro"; setting title exactly
  "Skip intros automatically" with footer "Skips the opening titles of TV episodes when their times are known.
  Otherwise a Skip Intro button shows while they play."; menu item exactly "Go to Time".
- Kids profiles: Skip Intro and Go to Time work there too (nothing to restrict).
- App Store: fine (playback convenience; third-party data credited).

## Intro range

`IntroRange(start: Double, end: Double, source: .server | .chapter | .database)`.

Sources, first usable one wins:
1. Server marker: Plex marker `type == "intro"` (`startTimeOffset`, `endTimeOffset`, ms); Jellyfin MediaSegment
   `Type == "Intro"` (`StartTicks`, `EndTicks`, 10,000,000 ticks a second). The media source protocol gets
   `introRange(for entry:) async -> ClosedRange<Double>?` with a nil default, beside `creditsStart(for:)`.
2. File chapter: a chapter whose name is an intro name ("intro", "opening", "opening credits", "opening titles",
   "title sequence", "main titles", "op"), matched case-insensitively as the whole name or as a whole word, never a
   name that also says "recap", "previously", "credits" (end), "ending", "outro", "preview".
3. TheIntroDB (above): the first `intro` entry with an `end_ms`; `start_ms == nil` means 0.

Plausible (else dropped, try the next source): length 5–300 s; start ≥ 0; end ≤ 50% of the duration when the duration
is known (> 0). Cached per episode (`showTMDBID-sSeason-eEpisode`) in a JSON file next to the app's other caches:
a found range 30 days, "none" 3 days, failures not cached.

## Behaviour (all players)

- Offered while `start ≤ position < end − 2`. Pressing Skip Intro seeks to `end`. It shows again if the viewer goes
  back into the intro.
- "Skip intros automatically" (per profile, default off): the first time playback is inside the intro (from `start` to
  `end − 5`), seek to `end` once per playback and show "Intro skipped" for 3 s (no button). Going back into the intro
  afterwards offers the button instead.
- Looked up when playback starts (not before the player knows it's an episode); nothing shows until found.

## Go to Time

`TimeEntry.seconds(from text: String) -> Double?` (AMDBKit):
"1:05:30" → 3930; "65:30" → 3930 (minutes:seconds); "45" → 2700 (a lone number is minutes); "1h5m" / "1h 5m 30s" /
"5m" / "90s" → as written; spaces trimmed; anything else (empty, letters, a field ≥ 60 in h:mm:ss minutes/seconds
places, negative) → nil. The player clamps to the duration.

- iPhone / iPad / Mac: tap the elapsed-time label (both layouts) → an alert "Go to Time" with a text field
  (placeholder "1:05:30", numbers-and-punctuation keyboard), "Go" and "Cancel". An invalid entry shows the alert's
  message "Type a time like 1:05:30, or 45 for 45 minutes." and keeps it open (or reopens it).
- Apple TV, both players: a "Go to Time" button in the swipe-down menus (beside Timing) opens a panel over the video
  with a text field (number pad), the current time and the length, and the hint "Type 1:05:30, or 45 for 45 minutes.
  Menu to close." Submitting a valid time seeks and closes; Menu closes without seeking.

## UI per platform (Skip Intro)

- iPhone / iPad / Mac: a "Skip Intro" pill at the bottom right over the video, visible even while the controls are
  hidden; above the controls when they show. VoiceOver label "Skip Intro".
- Apple TV, Apple's player: `AVPlayerViewController.contextualActions = [UIAction(title: "Skip Intro")]` while
  offered, `[]` otherwise.
- Apple TV, built-in player: a "Skip Intro" pill at the bottom right; while it shows, a click (Select) skips the intro
  instead of play/pause; Play/Pause still toggles.

## Tests

- AMDBKit: intro chapter names, plausibility, source order, TheIntroDB decoding (null start, 404, 429), cache TTLs,
  tracker offer window and the once-only auto skip, TimeEntry parsing.
- UI: iPhone demo player shows Skip Intro at a demo intro range and skipping moves the clock past it; Go to Time
  jumps; Apple TV built-in player (local test video) shows Skip Intro and Select skips; Go to Time panel jumps.
  Demo hook: a launch argument `-demoIntro <start>-<end>` gives the playing demo episode that intro range.
