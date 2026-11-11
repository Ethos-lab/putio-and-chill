# Profiles

Netflix-style profiles for Putio & Chill on iPhone, iPad, Mac and Apple TV. Everyone in a household shares one
put.io account and its media servers; each person picks their own profile and gets their own watch state, lists and
personal settings. Profiles are stored as files in the put.io account, so every device that signs in to it sees the
same profiles.

## Decisions (from the user)

- Per profile vs shared: the "personal vs house" split below.
- "Who's watching?": Apple TV asks on every launch; iPhone, iPad and Mac ask the first time on each device, then
  remember the last profile. Both even with one profile, so a second person is invited to add theirs (2026-11-09).
- A new profile can start with this device's watch history instead of it going into the main profile (2026-11-09).
- No locks: no PIN, no kids profiles (could come later).
- The main profile stays linked to put.io / Plex / Jellyfin watch state; other profiles use only their own file.
- Profiles need put.io. Without put.io the app works as one person, as today.
- Built-in pictures: about 12 movie-themed icons, each on its own colour gradient. iPhone, iPad and Mac can also use
  a photo.

## What a profile holds

Per profile (in the profile file):

- Name, picture (icon + colour, or a photo), created/updated dates, whether it's the main profile.
- Watch state: resume position and watched date per file, the Continue Watching history (today's watch log), and the
  subtitle chosen per file.
- What was seen (2026-11-10, user decision): "seen" belongs to the movie or episode, not the file. A mark per title
  (`m:<tmdb>`, `e:<tmdb>:<season>:<episode>`) with the date watched, or a dated "unwatched" mark after a rewatch
  (30 s or more into a newer play) or an un-mark on a server. Another copy of a seen title (downloaded again, another
  version, a server's copy) shows watched unless that file was played again since; resume positions stay per file.
  The main profile's marks include put.io's and the servers' watched state. Kept at the file's top level (`seen`), so
  an older build keeps them.
- Files gone (2026-11-10): positions and removed cards of files known to be gone for 30 days leave the profile (never
  one put.io wasn't sent yet, never a file still there; another source's file this device never had is never judged).
  Known gone (2026-11-11, review): a put.io file put.io itself answers 404 for (asked about one by one, a dozen per
  library update, each at most daily; deleted here counts too, until put.io says it's there), never one merely
  outside the library's folders, past the walk's folder cap or in a picked folder that failed; another source's video
  missing from a read of that source in full (a WebDAV or folder walk stopped at a limit, or passing over a folder,
  isn't one). When a file went missing is kept on the device, not in the profile.
- My List, followed shows (episode alerts follow the active profile), the IMDb watchlist link and its cached titles.
- Recent searches.
- Personal settings: audio language, subtitle language, subtitle style, autoplay next episode and its countdown,
  default resolution in Versions, one-tap Get and the Smart Get rule, episode alerts and their hour. Unknown
  settings (a newer build's) are kept and written back.

Shared by everyone (unchanged, on the device or in the account):

- put.io sign-in, Plex / Jellyfin / WebDAV servers, folders, the library and its matches and fixes.
- search-sources.json and search sources, the MDBList and OpenSubtitles keys, TMDB token.
- Library settings: auto update and interval, Movies/TV folders, season folders.
- File-deleting settings: Make Room, Keep One Version, auto-clean. They delete files everyone shares.
- Offline downloads on a device (the files are the device's; any profile can play them).
- Device settings (2026-11-09, user decision): prefer downloads, data-saver downloads and the unsupported-video
  player choice stay on each device; applying a profile never changes them (older profile files that carry them
  are read harmlessly: the values are ignored and kept in the file).

## Main profile and the others

- The first device to open this version (no profiles in put.io yet) makes its current data the **main profile**,
  named after the put.io username, with the first icon. Nothing is lost: today's positions, watch log, My List,
  followed shows and personal settings move into it.
- Any later device's existing data is **unclaimed** until someone picks on that device's first "Who's watching?":
  picking the main profile merges it into main (as before); adding a profile with "Start with this device's watch
  history" on gives it to the new profile and main is left as it was. Until the pick, the device shows nothing as
  any profile's.
- The main profile keeps today's behaviour exactly: it reads put.io's `start_from` and Plex / Jellyfin played state,
  sends positions back to put.io, and keeps the iCloud Keychain watch log and My List sync.
- Any other profile ignores put.io's `start_from` and the servers' played state, never sends positions to put.io or
  the servers, and syncs only through its profile file.
- The main profile can't be deleted. At most 6 profiles.
- Without put.io connected there are no profiles and no picker.

## Files in put.io

- Folder `Putio & Chill Profiles` at the top of put.io (created on first save).
- Per profile: `<id>.json` (the profile) and, with a photo, `<id>.jpg` (512 × 512 JPEG, centre-cropped square).
  `<id>` is a UUID made when the profile is created.
- The JSON carries a `version` (1). Unknown fields are kept on read and written back, so an older build doesn't
  strip what a newer one added.
- put.io can't overwrite a file in place: a save uploads the new file, then deletes the old one. If two files exist
  for one id, the newest (`updated_at`) is used and the other is deleted.
- The library ignores this folder (it holds no videos; it's also excluded explicitly so it never shows in Files as a
  title).

## Sync

- Each device keeps a local copy of every profile, so switching is instant and works offline.
- Read: at launch, when the app comes to the foreground, when switching profile, and when the picker opens.
- Write (active profile only): 30 seconds after the last change; at once when playback stops or the app goes to the
  background; not more than once a minute during playback.
- Merge (local copy with put.io's file, and with this device's changes since): per item, newest wins. Positions by
  their date; list entries (My List, followed shows) by when they were added or removed. Removals are kept as dated
  tombstones (pruned after 90 days) so a removed title doesn't come back from an older copy. Title marks: per title, newest
  wins (the same millisecond: unwatched wins, in every merge); unwatched marks pruned after 90 days, watched ones kept. Personal settings: the
  whole settings block, newest wins.
- A profile deleted on another device disappears at the next read; if it was active here, the picker shows.
- put.io unreachable: keep working on the local copy, retry the write later.

## Screens

Consistent with the app (dark glass, the welcome flow's poster wall and type).

**Who's watching?** (iPhone, iPad, Mac, Apple TV)

- The drifting poster wall behind, "Who's watching?" title, large round avatars with names, an "Add Profile" tile
  (hidden at 6), and a "Manage Profiles" button that turns each avatar into an edit button (pencil badge).
- Apple TV: one row of large avatars that lift and glow when focused; the last-used profile has focus.
- iPhone: a 2-column grid; iPad and Mac: a centred row/grid.
- Shown: Apple TV on every launch, even with one profile; iPhone, iPad, Mac when no profile has been picked on this
  device yet (also with one profile), and when the user taps their avatar.

**Switching**

- Apple TV: the sidebar's top row shows the active profile's avatar and name (today it shows the account); selecting
  it opens Who's watching?.
- iPhone, iPad, Mac: the active profile's avatar in the top bar (Home), opening Who's watching?.

**Profile editor** (add or edit)

- Name field (required, up to 20 characters, unique among profiles).
- Picture: the current picture large, a grid of the 12 icons, and "Choose Photo" (Photos picker; iPhone, iPad, Mac).
  Apple TV shows photos chosen elsewhere but offers only the icons.
- "Delete Profile" (not for the main profile), asking first: it deletes the profile's file and photo from put.io.
- Save writes the file at once.
- Adding a profile on a device whose history is still unclaimed shows a switch "Start with this device's watch
  history" (off by default) with one line under it: "Continue Watching, watched marks and My List from this
  [iPhone/iPad/Mac/Apple TV] go to this profile instead of [main profile's name]." On Apple TV the same switch is a
  toggle button.

**Avatars**

- 12 icons (SF Symbols, drawn by the app): `popcorn.fill`, `film.fill`, `movieclapper.fill`, `theatermasks.fill`,
  `tv.fill`, `gamecontroller.fill`, `crown.fill`, `star.fill`, `flame.fill`, `moon.stars.fill`, `pawprint.fill`,
  `headphones`; each with its own two-colour gradient. Stored in the file by name, so the set can grow.
- One `AvatarView` used everywhere (picker, sidebar, top bar, editor), sized per use.

**First launch**

- No extra step in the welcome flow: connecting put.io creates the main profile (first device) or, on a later device,
  leads to Who's watching? with the main profile and "Add Profile".

## Building it

Core (`AMDBKit`):

- `Profile` / `ProfileFile`: the file format (Codable, version 1, unknown fields kept) and `merge(local:remote:)`.
- `ProfileStore`: list, read, save (upload then delete old), delete, photo upload/download, in put.io's
  `Putio & Chill Profiles` folder. Needs a put.io upload call added to the put.io client (multipart POST to
  `https://upload.put.io/v2/files/upload` with `parent_id`).
- `Profiles` (observable): the profiles, the active one, switching, the 30-second write, the local copies.
- Applying a profile: `LibraryIndex` gets per-profile watch state (positions, watched dates, watch log) and a
  `followsSharedWatchState` flag (true only for the main profile) that gates put.io `start_from`, server played
  state and sending positions. `AppSettings` splits into the shared part and a `PersonalSettings` part that the
  active profile supplies. My List, followed shows, the IMDb watchlist link, recent searches and subtitle choices
  read and write the active profile.

App:

- `AvatarView`, `ProfilePicker` (Who's watching?), `ProfileEditor`, shared by iOS and tvOS where layout allows, with
  TV variants for focus.
- Root views: show the picker per the rules above; the sidebar/top-bar avatar.
- Demo mode: `-demoProfiles` gives three profiles with different watch states.

## Testing

- Unit: file round trip with unknown fields; merge (newest wins, tombstones, settings block); store save = upload
  then delete, duplicate cleanup, delete; a non-main profile ignores put.io `start_from` and never sends positions;
  migration of today's data into the main profile; switching swaps Continue Watching and My List.
- UI (demo, `-demoProfiles`): iPhone picker → pick a profile → its Continue Watching; edit a profile's name and icon;
  Apple TV shows the picker at launch and switches from the sidebar.

## Not in this version

PINs, kids profiles, per-profile media servers, per-profile Make Room / Keep One Version, profiles without put.io.
