# Build 55: credits detection and your rating

Approved 2026-11-10 (user: "Ok. Add imdb rating. Also the algorithm for detecting credits is very bad and detects late
sometimes"; build 55 started 2026-11-11: "Now do build 55 changes"). Optional Trakt sync is left out.

## App Store check (before anything is built)

- Credits markers come from Plex's and Jellyfin's own documented APIs, using the server address and token the user
  already gave the app. Chapters are read from the video file. Learned timing is stored on the device. Nothing is
  scraped, so 5.2 and 2.5.2 are fine.
- Ratings are kept in the user's own profile file in their put.io and on the device (5.1: no new data collected, no
  third party receives it).
- "Rate on IMDb" is a plain outbound link to the title's public page on imdb.com, which the IMDb app opens if it is
  installed. The app never signs in to IMDb, never asks for an IMDb password, and never writes to IMDb (5.2.2). The
  name appears as text only, with no logo and no imitation of IMDb's design (4.1, 5.2.1).
- Episode IMDb ids come from TMDB's official `external_ids` endpoint.

## 1. Credits detection

Today: `NextUp.creditsLength(duration:)` assumes the last 2.5% (20–60 s). It starts the Next Episode card late on
most episodes, whose credits run 60–120 s.

New: one resolver, `Credits.start(duration:hints:) -> CreditsStart?`, which returns when the credits start (seconds from
the start) and where that came from. The first layer that gives a plausible answer wins:

1. **Server marker** (`.server`)
   - Plex: `library/metadata/{ratingKey}?includeMarkers=1` returns `Marker` items with `type == "credits"` and
     `startTimeOffset` in ms. Use the marker flagged `final` if there is one, else the credits marker that starts last.
   - Jellyfin 10.10+: `MediaSegments/{itemId}?includeSegmentTypes=Outro` returns items with `Type == "Outro"` and
     `StartTicks` (10,000,000 ticks/s). Use the Outro that starts last. An older server answering 404 means no marker.
   - Fetched once when playback starts, through a new `MediaSource.creditsStart(for:)`. Defaults to nil for put.io,
     WebDAV and folders.
2. **Chapter** (`.chapter`), from the video's own chapters:
   - Built-in player: AetherEngine's `mediaChapters`.
   - Apple's player: `AVAsset` chapter metadata groups. For a non-HLS file only; put.io's HLS streams have none.
   - A chapter whose name matches a credits word wins: "credits", "end credits", "closing credits", "end titles",
     "générique", "abspann", "créditos", "titoli di coda", "aftiteling", "napisy końcowe", "титры", as whole words.
     "ending" and "outro" match only as the whole chapter name, optionally after "the" ("Ending", "The Outro"; not
     "A Happy Ending" or "Outro Song"). Matching ignores case and diacritics. Names with "opening" or "intro" never
     match.
   - Otherwise, the last chapter counts as the credits only when all of these hold:
     - there are at least 4 chapters;
     - the last one starts at or after 85% of the running time;
     - for an episode it lasts at most 180 s (a longer one is the last act); for a movie at most min(8 min, 12% of
       the running time);
     - the chapters are not evenly spaced. Automatic chapters every N minutes don't count: all durations except the
       last within 2 s of each other means they are automatic.
3. **Learned** (`.learned`), per show on this device, for episodes only.
   - When someone presses Next Episode earlier than the credits were expected, or closes the player within the
     window, the app records how long before the end that was.
   - The window is the last min(5% of the running time, 150 s), but not in the last 10 s. A stop further from the end
     is the viewer leaving early, not the credits. Samples an older build kept outside this window are ignored.
   - After 2 or more of a show's last 6 samples, the median is that show's credits length. A learned length over
     180 s is never used.
   - Pressing "Watch Credits" records nothing.
4. **Estimate** (`.estimate`)
   - Episodes: 3.5% of the running time, 30–90 s. That's about 50 s for 25 min and 90 s for 45 min or more.
   - Movies: as today, 2.5%, 20–60 s.

Plausibility check for layers 1–3: the start must lie between 50% of the running time and 5 s before the end.
Otherwise that layer is skipped.

Uses:
- The Next Episode card (iOS, iPad, Mac) and the next-offer actions (Apple TV) appear at `start`. Their behaviour
  after that is unchanged.
- Watched: `Watched.threshold(duration:creditsStart:)` = min(today's threshold, creditsStart) when a server,
  chapter or learned start is known and lies at or after 80% of the running time, so stopping in a movie's 12-minute
  credits counts as watched. An earlier found start (50–80%) may still bring the card, but never marks watched.
  `PlaybackSession` gets `creditsStart` from the player.

Demo and UI tests: `-demoCreditsAt <seconds>` acts as a server marker for the demo stream.

## 2. Your rating

- After watching: when the player closes and a movie or episode passed its watched point during this play, the app
  asks "How was it?". The conditions:
  - the profile's "Ask for a rating" setting is on (personal setting, on by default);
  - the title has no rating yet from this profile;
  - this device hasn't already asked about it for this profile.
  - With autoplay running through several episodes, it asks once, about the last one finished.
- The card:
  - shows the title (episode: show · S2 E4 · episode name) and ten choices, 1 to 10, with a star;
  - has Save, Not now, and on iPhone, iPad and Mac "Rate on IMDb". That saves first, then opens
    `https://www.imdb.com/title/<tt>/` for the movie or the episode. If the episode id is unknown it opens the show.
  - On Apple TV there is no browser, so there is no IMDb button.
- Stored per profile as `ratings` at the top level of the profile file: key → `{ "v": 1…10 or null, "at": date }`.
  - `at` is written as the file's other dates are, as `seen` does: ISO 8601 to the millisecond
    (`"2027-01-15T08:00:00.250Z"`). Reading also accepts a number of milliseconds since 1970.
  - Keys are the same as `seen`: `m:<tmdb>` / `e:<tmdb>:<s>:<e>`.
  - null clears a rating.
  - Lenient decoding; unreadable entries are kept and written back, as with `seen`.
  - Merge: newest `at` wins; on a tie, null wins.
  - A rating never goes to another put.io account's profile.
  - Ratings made while signed out are kept on the device and show only while signed out. The first time the app
    signs in to a put.io account that has no profiles yet, they go into the main profile it makes, like `seen` and
    My List, and the device keeps no copy of its own. If the account already has profiles, they stay on the device.
  - The device remembers which titles it asked about while signed out, apart from those asked while signed in; both
    go to that first main profile in the same way.
- Shown:
  - iOS title page meta line: "★ 8 Your rating" when rated, "Rate" when watched and unrated. Either opens the card.
  - Episode rows: "★ 8" before the IMDb score.
  - Apple TV: "Your rating 8/10" in the header's meta line and "Rated 8" in the episode subtitle.
  - When the profile has no rating of its own but its IMDb history has one, that shows as "★ 8 on IMDb", read-only.
- Settings → Playback (iOS) and the TV Settings playback section: "Ask for a rating after watching".

## Out of scope

Trakt sync; writing ratings anywhere but the profile file; rating seasons or whole shows; intro skipping.
