# Build 61: Downloads that work, Guest, profiles on a new device, Go to page, Watched marks, Audio

User feedback (2026-12-13), to fix on iPhone, iPad, Mac and Apple TV ("Fix all these in apple tv and macos app as
well"). User decisions: a built-in Guest profile; the OpenSubtitles key, username and password saved in a file in the
user's put.io (plain text, accepted); 3 downloads at a time.

Causes (read from main 10246b5; file:line in the investigation notes):
- An older file's download fails until it has been played: the player falls back from Apple's stream to the built-in
  player on the original file and remembers it (`PlaybackEngineMemory`); `OfflineDownloader` has no fallback and shows
  the raw system error. On the Mac (no built-in player) playing triggers put.io's MP4 conversion.
- Duplicates: downloads are keyed by put.io file id, not by title; the season check looks at the first copy of each
  episode only; failed or stopped stream downloads leave their partial download on disk under the title's name.
- No limit, queue or pause; stream downloads start over; no background-session wake-up handler.
- A download deleted outside the app (iPhone Storage, the system freeing space) still shows "Available offline".
- Subtitles: put.io's tracks are saved when a download starts (every language, no retry); nothing from OpenSubtitles.
- "On this device" in Library: one 300-pt card per record (every episode, queued and failed ones too), ungrouped.
- "Go to Show/Movie" exists only on Home cards (and tvOS wide cards).
- No Mark watched / Mark unwatched anywhere (the data model already lets a newer unwatched mark win).
- iPhone/iPad/Mac bottom bar has no Audio button; audio tracks only show inside the Subtitles sheet.
- A new device shows Home on the main profile while profiles load; if the read fails "Who's watching?" never shows.
- No profile count limit in the code; the "7" is a layout cut-off somewhere (to be found).
- No Guest profile exists.

## Global constraints

- Swift 6, SwiftUI + UIKit. Logic in AMDBCore/AMDBKit with Swift Testing (`cd AMDBCore && swift test`); UI in App/iOS
  (also the Mac Catalyst app) and App/tvOS; UI tests in App/UITests.
- Platforms: everything applies to iPhone, iPad, Mac and Apple TV, except downloads (sections 1–6), which exist only on
  iPhone, iPad and Mac. Mac Catalyst has no built-in player.
- Copy: no "torrent" anywhere; plain short words; the exact strings below.
- Kids profiles keep their rules (PIN to leave Kids, Settings and Manage Profiles; no deleting put.io files). Kids may
  use Go to page, Mark watched/unwatched and the Audio button.
- App Store: all of this is playback, library and settings convenience; fine.
- Build number 61; What to Test notes in docs/testflight/61.txt (never the word "torrent").

## 1. Download fallback (iOS, Mac)

- Route a download like the player: put.io's codec info decides when it says Apple can't play the file, even when
  put.io's "needs converting" flag is missing.
- iPhone/iPad: when an Apple-stream download fails at any step (playlist check, task error), delete its partial
  download, remember "built-in player" for the file (as the player does) and download the original file instead.
- Mac: when the Apple-stream download fails, ask put.io to convert the file (the path the Mac player uses), show
  "Converting for Mac…" while put.io converts, then stream the converted file. (As built: put.io gives no MP4 download
  link, so the Mac downloads the converted stream, not an MP4 file.)
- Never show a raw system error. Messages:
  - no connection: "Waiting for a connection" (the download continues by itself when the connection is back)
  - not enough space: "Not enough space on this device"
  - put.io gave no link (file deleted in put.io): "This file is no longer in put.io"
  - anything else: "Couldn't download. Tap to try again."

## 2. One download per title (iOS, Mac)

- A download belongs to a title key: `m:<tmdb>` for a movie, `e:<tmdb>:<season>:<episode>` for an episode, the put.io
  file id for an unmatched file.
- Download (title page, season, Library, Files) does nothing new when any copy of that title is already downloaded,
  waiting or downloading; the button shows that copy's state. Season downloads check every episode by title key.
- Files page: Download on a file whose title is already on the device shows "Already on this device".
- Cleanup at launch and after every failure or cancel: delete stream downloads and partial original files no record
  points to.
- Existing duplicates (same title key, two finished copies): at launch keep one (the copy played last, else the
  larger) and delete the others' files once.

## 3. Download queue (iOS, Mac)

- At most 3 downloads run at the same time; the rest are "Waiting", first come first served. The queue survives the app
  closing.
- Pause and Resume per download; "Pause All" / "Resume All" on the Downloads page. Paused downloads keep their data.
- Stream downloads resume where they stopped (suspend / reuse the session's task) instead of starting over; original
  files resume with resume data.
- Lost connection: running downloads become "Waiting for a connection" and continue when the connection is back.
- Background: handle the background session wake-up so downloads that finish while the app is suspended are recorded.

## 4. Downloads deleted outside the app (iOS, Mac)

- At launch and each time the app comes back to the foreground, check that every finished download's files exist.
- A missing one becomes "Removed from this device" with "Download Again" (one tap). Its offline subtitles are deleted
  too. Play streams as usual.

## 5. Subtitles with downloads (iOS, Mac)

- When a download finishes, for each language in the profile's subtitle languages (the profile that started it):
  put.io's track in that language if there is one, else the best OpenSubtitles match (by file hash, else TMDB id with
  season and episode), saved next to the download.
- Languages still missing are tried again at the next launch, at most once a day per download, and not on the day
  OpenSubtitles says the daily downloads are used up.
- The offline player lists every saved subtitle.

## 6. "On This Device" in Library (iOS, Mac)

- One poster card per movie and per show (poster, title, "Movie" or "3 episodes", size). Downloading, waiting, paused
  and failed items are not in this row; "Manage" opens the Downloads page, which shows the queue.
- Tap a movie: play it from the device. Tap a show: the Downloads page at that show.
- Hold (right-click on Mac): "Go to Movie" / "Go to Show", "Remove Download" / "Remove All Downloads".

## 7. Go to Show / Go to Movie everywhere (all platforms)

- Every long-press menu (right-click on Mac, hold Select on Apple TV) on a matched movie, show, episode or file offers
  "Go to Movie" or "Go to Show" as its first item: Library cards (movie, show, file), Files page rows, Downloads page
  items, Continue Watching, every poster grid and row (Home rows, charts, MDBList rows, search, person, Coming Up,
  recommendations, IMDb watchlist, My List — "Open" becomes "Go to Movie/Show"), Surprise Me alternatives; Apple TV
  Library cards, Files rows and poster buttons.
- Grids that had no menu get one with this item (plus their existing actions). Unmatched files keep "Fix Match…".
- One shared modifier on iOS and one on tvOS, so new places get it by default.

## 8. Mark watched / unwatched (all platforms)

- Episode menu (iOS episode row menu, tvOS episode menu): "Mark as Watched" when not watched, "Mark as Unwatched" when
  watched.
- Season (iOS season menu, tvOS season chip hold): "Mark Season as Watched" unless every episode is watched;
  "Mark Season as Unwatched" when any episode is watched.
- Movie and show (title page menu and Library menu): "Mark as Watched" / "Mark as Unwatched"; for a show it applies to
  every episode.
- Watched writes a watched title mark (newest wins), the finished position and a watch-log entry, the same as finishing
  playback. Unwatched writes an unwatched title mark, clears the positions of every copy, drops the auto-clean
  "finished" entry and adds a watch-log entry with a new `unwatched: true` key (not `watched = false`) so other devices follow. For the main profile it
  also clears put.io's `start_from` and marks the item played / unplayed on Plex and Jellyfin.
- A show's "all watched" is judged by its copies in the library (the episodes the library knows about).
- Known gaps: copies that exist only on a device (not in the library) are not counted; and a put.io reset race (a reset
  from put.io can bring back a position that was just cleared).
- Guest can't mark (nothing is recorded); the items are hidden there.

## 9. Audio button (iOS, Mac; check Apple TV)

- When the playing file has more than one audio track, an "Audio" button (speaker icon) sits next to "Subtitles" in
  every player layout. It opens a menu of the tracks (language, name, channels such as "5.1"), the current one checked. As built: put.io's HLS track
  labels carry no channel count, so none is shown for them. The audio choice moved out of the Subtitles sheet into
  this button.
- Apple TV: keep the built-in player's Audio menu; make sure Apple's player offers its own audio picker for a
  multi-audio file, and add an Audio menu to its transport bar if it doesn't.
- Check whether put.io's stream carries every audio track. If it carries only one, the Audio menu adds
  "More tracks in the original file" (iOS) which switches to the built-in player.

## 10. Profiles on a new device (all platforms)

- With put.io connected and no profile remembered on this device (always on Apple TV), the app shows a full-screen
  "Getting your profiles…" with a progress bar (library, account, each profile file) instead of Home. Then
  "Who's watching?". Home only appears after a profile is picked.
- If reading the profiles fails: "Couldn't load your profiles." with "Try Again" and "Continue as Guest".
- Profile files are read a few at a time (up to 6 at once), not one by one.

## 11. Up to 100 profiles (all platforms)

- Find the screen that stops at 7 (picker, Manage Profiles, the profile switcher menu, Settings, Apple TV picker) and
  make every list show all profiles: iPhone and iPad pickers scroll; Apple TV's picker becomes a grid of 6 per row that
  scrolls down.
- Add Profile until there are 100 (Guest not counted); at 100 it's hidden and Manage Profiles says
  "100 profiles is the most."
- Tested with 100 profiles in demo mode on iPhone, iPad, Mac and Apple TV.

## 12. Guest (all platforms)

- Every account has a Guest profile, built in (fixed id, no put.io file), named "Guest", shown last in
  "Who's watching?" on every device.
- Guest can't be deleted, renamed, given another picture, a PIN or Kids rules, or an IMDb link; its editor shows
  "Guest doesn't keep history. Anyone can watch here without changing your profiles."
- Guest records nothing: no watch log, saved positions, seen or watched marks, ratings, My List, followed shows,
  recent searches or subtitle choices are kept or synced (put.io, Plex, Jellyfin, IMDb, the profile file). Within one
  session positions stay in memory so Resume works until the app closes or another profile is picked. My List and
  rating buttons are hidden for Guest. Auto-clean ignores Guest.
- Guest uses the device's language for subtitles and the app's default settings.
- A profile named "Guest" (any case) that isn't the main or a Kids profile is replaced: its file is deleted in put.io
  (put.io keeps it in Trash) the first time any device sees it.

## 13. OpenSubtitles once per put.io account (all platforms)

- The key, username and password live in `settings.json` in the "Putio & Chill Profiles" folder in put.io:
  `{"version":1,"openSubtitles":{"apiKey":"…","username":"…","password":"…"}}` (any part may be missing; other keys
  kept as read).
- Entering them in Settings on any device writes the file; every device reads it at launch and after a profile refresh
  and signs in by itself. Signing out of OpenSubtitles removes the account from the file. The Keychain keeps a copy for
  offline use. A device copies its Keychain values into the file only on its first read per put.io account; an
  account switch forgets the Keychain values; deleting the file in put.io signs every device out of OpenSubtitles. The bundled key, when the app has one, is still used when the file has no key.
- Settings footer: "Saved in your put.io, so all your devices use it."
- Kids and Guest don't see this section.

## Testing

- Unit tests for: title keys and duplicate checks, the queue (limit 3, order, pause/resume, connection loss), the
  fallback decision and error messages, missing-file detection, subtitle language selection and retry rules, watched /
  unwatched writes (incl. watch log and newest-wins), Guest recording nothing, profile loading states, settings.json
  read/write and merge, profile count limit.
- UI checks in the simulators (iPhone 17, iPad, Apple TV) and the Mac app in demo mode: On This Device row, menus with
  Go to page, mark watched/unwatched, the Audio button with a multi-audio test file from /Volumes/Dev/TestMedia, the
  loading screen, 100 profiles, Guest.
- Never use the real put.io account for writes; never play or download on it in checks.
