# Welcome flow: add any library on first launch

The user asked (2026-11-05) for a much better onboarding where people can add any media server.

## Decisions (user)

- Two screens: a welcome screen, then a library picker ("Where are your movies?").
- On iPhone, iPad, Mac **and** Apple TV.
- Nothing about Get & Watch or the search sources file in onboarding.

## Screens

### 1. Welcome

- **Background:** a full-screen wall of trending posters from TMDB (`CatalogService.trending(nil)`), several columns
  drifting slowly, dimmed with a dark gradient. Without posters (offline, no catalog yet) it shows the app's ambient
  gradient.
- **Text:** the wordmark "Putio & Chill", and below it "Your movies and shows, from everywhere."
- **Button:** "Get started", which goes to the library picker.
- **Builds without a bundled TMDB token:**
  - the TMDB token field and Verify button sit on this screen, and "Get started" is disabled until the catalog works;
  - release builds bundle the token and never show the field.

### 2. Where are your movies?

- **Subtitle:** "Add as many as you like. You can change them later in Settings → Media Servers."
- **One card per library type**, using generic SF Symbols, never the companies' logos:

| Card | Symbol | Line | Opens |
| --- | --- | --- | --- |
| put.io | `icloud.and.arrow.down` | Cloud downloads | put.io web sign-in (iOS) / the put.io code + QR screen (TV) |
| Plex | `play.rectangle.on.rectangle` | Your Plex servers | Add Plex (plex.tv/link PIN) |
| Jellyfin | `server.rack` | Your Jellyfin server | Add Jellyfin (address, then Quick Connect or password) |
| WebDAV | `externaldrive.connected.to.line.below` | A NAS or computer | Add WebDAV |
| Folder | `folder` | Files, SMB, USB, iCloud | The Files folder picker (iPhone, iPad, Mac only) |

- **Card states:**
  - not added;
  - added: a green check, and the account or server name, or "N servers" / "N folders" when there's more than one.
- **Tapping cards:**
  - put.io and Plex: one account each. Tapping an added one shows its name; no sign-out here, that's in Settings.
  - Jellyfin, WebDAV and Folder: a tap adds another.
- **Bottom button:**
  - iPhone, iPad and Mac: "Start watching" with one or more libraries, "Just browse for now" with none. Either one
    finishes onboarding (`amdb.onboarded = true`).
  - Apple TV: "Start watching", enabled once a library is added. TV browsing without a library isn't built.
- **Layout:**
  - iPhone: 2-column grid.
  - iPad and Mac: 3 columns, centered, at most 900 pt wide.
  - Apple TV: one row of 4 large focusable cards that lift on focus.

### Removed from onboarding

- The MDBList key step. The key is bundled, and Settings still has the field.
- The notification permission request. It's already asked when an alert is turned on.

## Who sees it

- **iPhone, iPad and Mac:**
  - the welcome flow shows while `amdb.onboarded` is false, as onboarding does today;
  - `-demoOnboarding` shows it in demo mode;
  - existing users (flag true) never see it.
- **Apple TV:**
  - the welcome flow replaces the first-launch `TVSignInView`. It shows while no library is connected, or while the
    new flag `amdb.tv.welcomed` is false;
  - a TV that already has a library when the app updates sets the flag at launch, so it never sees the flow;
  - `-demoOnboarding` shows it on TV too;
  - `TVSignInView` stays for "Sign in to put.io" from inside the app (`router.showSignIn`).

## Pieces

- **`LibraryChoices`** (AMDBKit, pure): from the put.io account name, the Plex account, the Jellyfin servers, the
  WebDAV servers and the folders, it builds `[LibraryChoice]`, each with `kind`, `isAdded` and `detail`. The detail is
  the account or server name, "2 servers" or "3 folders". `available(on:)` drops `.folder` on tvOS.
- **`PosterWall`** (SharedUI): drifting columns of poster images from a list of paths, with a fallback gradient.
  Respects Reduce Motion (no drifting).
- **`WelcomeFlow`** (iOS): a two-page NavigationStack, the `LibraryCard` grid, and the existing sheets
  (`AddPlexView`, `AddJellyfinView`, `AddWebDAVView`, `.addFolderFlow`, and put.io sign-in through
  `PutioSignInButton`'s logic).
- **`TVWelcomeFlow`** (tvOS): the same two pages, plus `TVAddPlexView`, `TVAddJellyfinView`, `TVAddWebDAVView`, and
  the put.io code screen's content taken out of `TVSignInView` so both can use it.
- **Replaced:** `OnboardingView` (iOS) and the `!app.isSignedIn` branch of `TVRootView`.

## Testing

- **Unit (`LibraryChoicesTests`):**
  - empty state;
  - put.io name;
  - Plex account;
  - two Jellyfin servers → "2 servers";
  - folders dropped on tvOS.
- **UI (iPhone, demo, `-demoOnboarding`):**
  - welcome shows → Get started → five cards → "Just browse for now" enters the app (Home).
  - The demo put.io is connected, so its card shows a check and the button reads "Start watching".
- **UI (Apple TV, demo, `-demoOnboarding`):** welcome → Get started → four cards → Start watching enters the app.
- **Screenshots** of both platforms for the user before any build. Package tests, iOS, tvOS and Catalyst builds.
