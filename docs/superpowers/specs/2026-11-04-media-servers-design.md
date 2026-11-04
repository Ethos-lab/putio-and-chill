# Media Servers in Putio & Chill

Bring Chill Player's sources work into Putio & Chill: multiple libraries (put.io, Jellyfin, Plex, WebDAV, Files-app
folders), and browsing without put.io. Where to Watch stays out (decided 2026-10-29).

## Decisions (user, 2026-11-04)

- **put.io is optional.** Someone with only Plex, Jellyfin, WebDAV or folders can use the app, as in Chill Player.
- **The page is named Media Servers.** Settings → Media Servers lists put.io, Jellyfin, Plex, WebDAV and folders.
  Settings → Sources stays the page for `search-sources.json`.
- **Get is shown only when it can work.**
  - These are shown only when put.io is connected **and** `search-sources.json` was read from it with at least one
    source switched on:
    - Get & Watch, Get Whole Season, Versions / Other Versions / Choose Version;
    - the player's Get Next Episode;
    - the Siri "get" intent's offer;
    - Settings → Smart Get.
  - Otherwise none of these appear.
  - Settings → Sources still appears whenever put.io is connected, so the file's status is visible.
  - The App Review notes for the next submission say that Get appears once the file is in put.io.

## How it's brought over

Chill Player's commits are cherry-picked in order onto a branch `media-servers` in chill-ipad, resolving conflicts by
hand.

**Groups taken** (hashes in chill-player):
1. **Browsing without put.io:**
   - `edebbea` Browse without a put.io account;
   - `d09359e`, `493eae7` (its fixes).
2. **Multi-source foundation and Jellyfin:**
   - `7870638`..`8aba95e`, all commits from "Spec: multiple sources and Jellyfin" through "Apple TV: Files tab only
     with put.io", including `fa248e8` "put.io screens and Download season only with put.io".
3. **Plex:** `98fbeee`..`3b17258`.
4. **WebDAV and folders:** `c05476a`..`761928a`.

**Skipped:**
- Chill Player's removal of torrents, Get, transfers and search;
- the IMDb → TMDB/Trakt replacements and the MyMoviz removal;
- the "Chill Player/…" folder names, App Store docs, signing and screenshots;
- the demo's public-domain catalog;
- the "OpenSubtitles only with the user's own key" change, and the wording changes made for the store;
- Where to Watch, and the build-number commits.

Inside taken commits, hunks that only exist because of skipped work (store wording, "Chill Player/" paths, the removed
Get code) are resolved toward Putio & Chill's current code.

## Adaptations for Putio & Chill

1. **Naming.**
   - Everything the user sees that says "Sources" for media libraries becomes "Media Servers": Settings rows, the
     Library card, the Apple TV sidebar, empty states.
   - Chill Player's Settings `SourcesView` / `TVSourcesView` become `MediaServersView` / `TVMediaServersView`.
   - Code names that clash with the search-sources code are renamed, keeping the `MediaSource` /
     `SourceRegistry` type names:
     - the AppModel property and settings keys `sources` → `mediaServers`;
     - the folder `AMDBKit/Sources` → `AMDBKit/MediaServers`.
   - `AppSettings.sources` stays the search-source switches.
2. **The Get gate.**
   - `AppModel.canGet` = put.io connected ∧ the sources file loaded ∧ at least one source enabled. It is observable.
   - Every Get / Versions / Smart Get entry point checks it:
     - iOS: ActionViews, EpisodeList, the season button, PlayerScreen next-up, AMDBIntents, Settings;
     - tvOS: TVTitleView, the episode menu, TVPlayer next-up, TVSettings.
   - With put.io but no file, a title page shows Play when the title is in a library, and nothing to get otherwise.
3. **put.io-only actions act only on put.io copies.**
   - `RoomPlanner` and `VersionReplacer` only consider entries whose source is put.io.
   - "In put.io" marks, `isSeasonInPutio`, and `completedHashes` count only put.io copies.
   - Make Room, Keep one version, Files, Trash, put.io Downloads and Delete from put.io exist only with put.io.
4. **Title actions with several libraries.** Play uses the best copy across all libraries: Chill Player's rule, last
   watched first. With the Get gate open, Get and Versions still offer getting a title into put.io when no put.io copy
   exists. A Plex or Jellyfin copy doesn't hide Get, but Play comes first.
5. **Search sources need put.io.**
   - `SourcesFileLoader` reads only when put.io is connected, and forgets on sign-out (as now).
   - Signing in to put.io later reads it, and opens the Get gate if the file is there.
6. **Watch state** follows Chill Player:
   - put.io positions go to put.io;
   - Jellyfin / Plex positions and watched marks go to the server;
   - WebDAV / folder positions stay on the device and in iCloud.
   - Cross-device resume and the watch log stay put.io's.

## Testing

- **Chill Player's tests come along:**
  - unit: sources, Jellyfin, Plex, WebDAV, folders;
  - hermetic UI tests;
  - the opt-in end-to-end tests, which need the Docker servers recreated from `~/Downloads/JellyfinTest`.
- **New unit tests:**
  - the Get gate (put.io missing, file missing, all sources off, all present);
  - RoomPlanner and VersionReplacer ignore non-put.io entries;
  - signing out of put.io hides Get and keeps Plex playable.
- **New UI tests (demo):**
  - no put.io → no Get anywhere;
  - put.io with sources → Get shows;
  - Settings shows both Media Servers and Sources.
- **Builds:** iOS, tvOS, Catalyst; `check-no-sources.sh`.
- **Known gaps:** Plex has never been tested on a live server. SMB and iCloud folders haven't been tested on a real
  device.
