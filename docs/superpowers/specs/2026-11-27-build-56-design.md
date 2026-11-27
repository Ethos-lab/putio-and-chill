# Build 56: age ratings, Kids profiles, subtitles, unlimited profiles, Surprise Me

Approved 2026-11-27. User requests: "For each movie and tv series include age rating"; "Add Kids account type (include
child's age and it only shows tv/movies with age ratings that are appropriate for that age. everything else is
hidden)"; "select multiple languages for subtitle preference"; "Subtitle option when playing should group by
language"; "subtitle timing control should either be on top or be separate from subtitle selection" (−10 s took 20
presses); "remove the 6 profiles limit"; Surprise Me: "not feeling it list selects from movies i have already seen.
The shuffle button is hard to reach". Decisions: PIN lock (b), unrated hidden (a), PG/TV-PG from 8 (a), everything in
build 56.

## App Store check (before anything is built)

- Age ratings come from TMDB's official `release_dates` (movies) and `content_ratings` (TV) endpoints, the same API
  and key the app already uses. Nothing scraped (5.2, 2.5.2).
- Kids profiles are a parental filter inside a general app, not a Kids Category app, so 1.3 doesn't apply. The only
  new personal data is the child's birth month and year, kept in the account's own profile file in put.io (5.1.1;
  nothing sent anywhere new). Kids profiles never show Get or torrent search.
- Subtitle, timing, profile and Surprise Me changes are UI and local data only.

## 1. Age rating

- Details for a movie add `release_dates`, for a show `content_ratings`, to the existing `append_to_response`.
- `AgeRating` (AMDBCore): the certification string and its country. Picked for the device's region
  (`Locale.current.region`), else the US one, else none. For movies, prefer the theatrical release types (3, then 2,
  then any) with a non-empty certification.
- Shown:
  - iOS, iPad, Mac title page: an outlined badge first in the meta line (`PG-13 · 2024 · 2h 10m`).
  - Apple TV title header: the same badge in the meta line.
  - Episodes use the show's rating. No rating: nothing shown (no "NR").
- Not on posters in rows.

## 2. Kids profiles

### Profile

- `Profile.kids: KidsInfo?` with `birthYear`, `birthMonth` (1–12). Nil = an ordinary profile. Lenient decoding; an
  older build reading the file keeps the field (unknown keys are kept, as today).
- Age = whole years from the first of the birth month to today, recomputed each time (so the filter loosens as the
  child grows).
- The main profile can never be a Kids profile. Only a non-Kids profile can create or edit a Kids profile.
- The profile editor (iOS and tvOS): a "Kids profile" switch, then birth month and year pickers.

### PIN

- Created with the first Kids profile (asked twice). 4 digits.
- Stored in the main profile's file as `kidsPin: { "salt": base64, "hash": base64, "at": ISO ms date }`:
  PBKDF2-HMAC-SHA256, 100,000 rounds, 16-byte random salt, 32-byte hash. Newest `at` wins on merge. Never stored or
  logged in plain text. (4 digits is a parental lock, not security against an adult.)
- Asked for: leaving a Kids profile (Who's watching? from inside it, or switching profile any other way), opening
  Settings, Manage Profiles, and editing or deleting any profile while a Kids profile is active.
- Not asked: switching into a Kids profile.
- 5 wrong tries in a row → the prompt refuses for 60 s (per device, survives relaunch).
- "Forgot PIN?": sign in to put.io again (put.io's own sign-in page; the account must be the same one). Success →
  set a new PIN. The app never sees the put.io password.
- Changing the PIN: Settings → Profiles (outside a Kids profile), after entering the current one.
- Apple TV: when the last profile used on this device was a Kids profile, the app opens straight into it instead of
  asking Who's watching? at launch. iPhone/iPad/Mac already reopen the last profile.
- Deleting the last Kids profile keeps the PIN (harmless; reused if another is made).

### What a Kids profile sees

- `KidsFilter.allows(rating: AgeRating?, age: Int) -> Bool`. Minimum age per certification:
  - US movies: G 0, PG 8, PG-13 13, R 17, NC-17 18. US TV: TV-Y 0, TV-G 0, TV-Y7 7, TV-PG 8, TV-14 14, TV-MA 17.
  - GB: U 0, PG 8, 12A 12, 12 12, 15 15, 18 18, R18 18. AU: G 0, PG 8, M 15, MA15+ 15, R18+ 18, X18+ 18.
    FR: U 0, TP 0, 10 10, 12 12, 16 16, 18 18. NL: AL 0, 6 6, 9 9, 12 12, 14 14, 16 16, 18 18.
    CA: G 0, PG 8, 14A 14, 18A 18, R 18, A 18.
  - Any other code: its leading number (FSK 12 → 12, "16+" → 16, "0" → 0). No number and not in a table → unknown.
  - Unknown, missing, "NR", "Unrated", empty → not allowed.
- Hidden unless allowed: Home rows, Search, title pages (a deep link to a hidden title shows "Not available in this
  profile"), person pages' credits, recommendations and similar titles, Surprise Me and Blast from the Past, Continue
  Watching and Up Next, My List, Ask AMDB results, the library (put.io and media servers; files not matched to a
  title are hidden), Top Shelf, Siri/Shortcuts results, Spotlight.
- Hidden completely: Get and all torrent search, put.io folder/file browsing, the search sources file, IMDb history
  and watchlist sync, the "Rate on IMDb" link, Settings (behind the PIN).
- Ratings come from `CertificationStore` (AMDBKit): looks up a title's rating once (`movie/{id}/release_dates` or
  `tv/{id}/content_ratings`), keeps it on the device for 30 days (unknown answers for 7 days), at most 4 lookups at
  once. Titles show only once their rating is known and allowed, so nothing unsuitable flashes up. Rows may fill in a
  moment later the first time.

## 3. Several subtitle languages

- Personal settings: `subtitleLanguages: [String]` (ISO 639-1, ordered; empty = subtitles off). The profile file and
  app settings keep writing `subtitleLanguage` = the first entry (nil when empty) so older builds still work; reading
  falls back to `[subtitleLanguage]` when `subtitleLanguages` is absent.
- Settings (iOS: Playback; tvOS: playback section): "Subtitle Languages" list. Add a language, remove, reorder
  (iOS drag; tvOS move up/down). "Off" when empty.
- Automatic choice at playback: go through the languages in order; the first one with any subtitle wins. Within a
  language the current source order is kept. OpenSubtitles searches the preferred languages in order and stops at
  the first with results.
- The OpenSubtitles search language picker in the player starts at the first preferred language.

## 4. Subtitle list grouped by language

- iOS/iPad/Mac sheet and the tvOS menu: Off first, then one section per language: preferred languages first in their
  order, then the rest alphabetically by name; tracks with no language last under "Other".
- Each row says its source: the put.io/source name, "In the File", "OpenSubtitles" (plus "matches this file" when it
  does), or "In the Video".
- OpenSubtitles search stays where it is (a "Search OpenSubtitles" action below the language groups); its results
  join their language's section.
- tvOS has one menu level: each language is a gray header.

## 5. Timing

- Steps: −5, −1, −0.5, +0.5, +1, +5 s, and Reset (to 0). Shown only while one of the app's own subtitles is on.
- tvOS: its own "Timing" menu in the transport bar (Apple's player and the built-in player), next to Subtitles. The
  first row shows the current offset ("In sync" / "−10.0 s"). Choosing a step keeps the menu open
  (`keepsMenuPresented`) and updates the offset row.
- iOS/iPad/Mac: the timing row is the first section of the Subtitles sheet, with the same steps and Reset.

## 6. Unlimited profiles

- Remove `Profiles.maxCount` and its refusal.
- Who's watching? scrolls: iOS/iPad/Mac vertically (grid as today), Apple TV horizontally (one row).

## 7. Surprise Me

- The first roll waits for the watch history read already running (up to 3 s). When the history changes later, the
  pick and alternatives are filtered again: a seen pick is replaced by the first unseen alternative, seen
  alternatives are dropped and topped up from the same results.
- "Seen" for Surprise Me = the current watched titles, plus titles this profile rated in the app (build 55).
- "Seen it" on the pick (iOS button in the actions row, tvOS button) and in each alternative's context menu: marks
  the title watched for this profile (the existing title marks), then replaces it.
- When the IMDb ratings are private, the page shows the existing one-line note.
- iOS/iPad: Shuffle moves to a fixed spot at the bottom trailing corner, below the "Not feeling it?" strip, and no
  longer moves with the text. Swipe left still shuffles. tvOS: Shuffle sits right after Watch.

## Out of scope

Per-title "allow anyway" for Kids; screen-time limits; Screen Time / Family Controls; age ratings on posters;
intro skipping; Trakt.
