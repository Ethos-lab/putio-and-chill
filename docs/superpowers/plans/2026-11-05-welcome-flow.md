# Welcome Flow Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A two-screen first launch (a welcome over a poster wall, then "Where are your movies?" with a card per library
type) on iPhone, iPad, Mac and Apple TV.

**Architecture:**
- A pure `LibraryChoices` in AMDBKit turns the app's state into card states.
- The SharedUI `PosterWall` draws the background.
- iOS `WelcomeFlow` and tvOS `TVWelcomeFlow` reuse the existing add-library sheets.

**Tech Stack:** SwiftUI (iOS 26 / tvOS 26), Swift Testing, XCUITest.

Spec: `docs/superpowers/specs/2026-11-05-welcome-flow-design.md`

## Global Constraints

- **Wording:**
  - welcome line: "Your movies and shows, from everywhere.";
  - button: "Get started";
  - picker title: "Where are your movies?";
  - picker subtitle: "Add as many as you like. You can change them later in Settings → Media Servers.";
  - bottom button: "Start watching" (any library), "Just browse for now" (none; not on TV).
- **Card symbols and lines:**
  - put.io: `icloud.and.arrow.down`, "Cloud downloads";
  - Plex: `play.rectangle.on.rectangle`, "Your Plex servers";
  - Jellyfin: `server.rack`, "Your Jellyfin server";
  - WebDAV: `externaldrive.connected.to.line.below`, "A NAS or computer";
  - Folder: `folder`, "Files, SMB, USB, iCloud".
- No company logos. No Get & Watch or sources-file wording.
- **The Apple TV** has no Folder card and needs a library before "Start watching".
- **Flags:**
  - iOS: `amdb.onboarded`, as today;
  - TV: `amdb.tv.welcomed`, set at launch when a library already exists;
  - `-demoOnboarding` shows the flow in demo on both.
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- **Checks:** `cd AMDBCore && swift test`; iOS and tvOS builds with `ARCHS=arm64 ONLY_ACTIVE_ARCH=YES` after
  `xcodegen generate -q`.

---

### Task 1: LibraryChoices

**Files:**
- Create: `AMDBCore/Sources/AMDBKit/LibraryChoices.swift`
- Test: `AMDBCore/Tests/AMDBKitTests/LibraryChoicesTests.swift`

**Interfaces:**
- Produces:
  - `LibraryKind` (`putio`, `plex`, `jellyfin`, `webdav`, `folder`);
  - `LibraryChoice` (`kind`, `isAdded`, `detail`);
  - `LibraryChoices.make(...)`;
  - `AppModel.libraryChoices(putioName:includeFolders:)`.

- [ ] **Step 1: Write the failing tests.**

```swift
import Testing
@testable import AMDBKit

@Suite struct LibraryChoicesTests {
    @Test func nothingAdded() {
        let choices = LibraryChoices.make(putio: nil, plex: nil, jellyfin: [], webdav: [], folders: [], includeFolders: true)
        #expect(choices.map(\.kind) == [.putio, .plex, .jellyfin, .webdav, .folder])
        #expect(choices.allSatisfy { !$0.isAdded && $0.detail == nil })
    }

    @Test func addedOnesSayWhoOrHowMany() {
        let choices = LibraryChoices.make(putio: "amir", plex: "amir_plex", jellyfin: ["Home", "Cabin"], webdav: ["NAS"],
                                          folders: ["Movies", "Shows", "Kids"], includeFolders: true)
        #expect(choices.map(\.detail) == ["amir", "amir_plex", "2 servers", "NAS", "3 folders"])
        #expect(choices.allSatisfy(\.isAdded))
    }

    @Test func putioWithoutANameYet() {
        let choices = LibraryChoices.make(putio: "", plex: nil, jellyfin: [], webdav: [], folders: [], includeFolders: false)
        #expect(choices.first == LibraryChoice(kind: .putio, isAdded: true, detail: "Connected"))
        #expect(choices.map(\.kind) == [.putio, .plex, .jellyfin, .webdav])   // no folders on Apple TV
    }
}
```

- [ ] **Step 2:** `swift test --filter LibraryChoicesTests` → FAIL (types missing).
- [ ] **Step 3: Implement.**

```swift
import Foundation

/// A kind of library the welcome flow and Media Servers offer.
public enum LibraryKind: String, CaseIterable, Sendable, Identifiable {
    case putio, plex, jellyfin, webdav, folder
    public var id: String { rawValue }
}

/// One card: added or not, and who or how many when added.
public struct LibraryChoice: Identifiable, Equatable, Sendable {
    public let kind: LibraryKind
    public let isAdded: Bool
    /// The account or server name, "2 servers" / "3 folders", "Connected"; nil when not added.
    public let detail: String?
    public var id: String { kind.rawValue }
    public init(kind: LibraryKind, isAdded: Bool, detail: String?) { self.kind = kind; self.isAdded = isAdded; self.detail = detail }
}

public enum LibraryChoices {
    /// `putio`: the account name ("" while it's being read), nil when not connected. `plex`: the Plex account's name.
    public static func make(putio: String?, plex: String?, jellyfin: [String], webdav: [String], folders: [String],
                            includeFolders: Bool) -> [LibraryChoice] {
        func single(_ kind: LibraryKind, _ name: String?) -> LibraryChoice {
            guard let name else { return LibraryChoice(kind: kind, isAdded: false, detail: nil) }
            return LibraryChoice(kind: kind, isAdded: true, detail: name.isEmpty ? "Connected" : name)
        }
        func many(_ kind: LibraryKind, _ names: [String], _ noun: String) -> LibraryChoice {
            switch names.count {
            case 0: LibraryChoice(kind: kind, isAdded: false, detail: nil)
            case 1: LibraryChoice(kind: kind, isAdded: true, detail: names[0])
            default: LibraryChoice(kind: kind, isAdded: true, detail: "\(names.count) \(noun)")
            }
        }
        var choices = [single(.putio, putio), single(.plex, plex), many(.jellyfin, jellyfin, "servers"),
                       many(.webdav, webdav, "servers")]
        if includeFolders { choices.append(many(.folder, folders, "folders")) }
        return choices
    }
}

public extension AppModel {
    /// The cards for this app's state. `putioName`: put.io's account name once read.
    func libraryChoices(putioName: String?, includeFolders: Bool) -> [LibraryChoice] {
        LibraryChoices.make(putio: putio == nil ? nil : (putioName ?? ""), plex: registry.plexAccount?.username,
                            jellyfin: registry.servers.map(\.name), webdav: registry.webdavServers.map(\.name),
                            folders: registry.folders.map(\.name), includeFolders: includeFolders)
    }
}
```

- [ ] **Step 4:** Tests PASS. Commit "LibraryChoices: what the welcome flow's library cards show".

### Task 2: PosterWall

**Files:**
- Create: `App/SharedUI/PosterWall.swift`

- [ ] **Step 1: Write `PosterWall`.**
  - Takes `paths: [String]` and gets them from `app.catalog?.trending(nil)` in a `.task`.
  - Draws columns of `RemoteImage(path:size:"w342")` (iOS: 4 columns, TV: 7). Each column is offset by a slow
    `TimelineView(.animation)`: odd columns drift up, even ones down, about 8 pt/s, wrapping by repeating the column's
    posters twice.
  - Overlays `LinearGradient(.black.opacity(0.35) → .black.opacity(0.95))`.
  - With `accessibilityReduceMotion` the columns stay still. With no paths it shows `Color.black` plus the app's
    ambient background.
- [ ] **Step 2:** Build iOS and tvOS. Commit "PosterWall: the welcome screen's drifting posters".

### Task 3: WelcomeFlow (iPhone, iPad, Mac)

**Files:**
- Create: `App/iOS/Onboarding/WelcomeFlow.swift`, which holds `WelcomeFlow`, `WelcomeScreen`, `LibraryPicker` and
  `LibraryCard`.
- Modify:
  - `App/iOS/Shell/RootView.swift`: show `WelcomeFlow()` instead of `OnboardingView()`;
  - `App/iOS/Onboarding/PutioSignIn.swift`: move `PutioSignInButton.signIn` into a reusable
    `PutioWebSignIn.run(app:session:)` so a card can call it.
- Delete: `App/iOS/Onboarding/OnboardingView.swift`. Keep the `PutioConfig` enum, moved into `PutioSignIn.swift`.

**Behaviour:**
- **`WelcomeScreen`:**
  - `PosterWall` behind; the wordmark (`.system(size: 52, weight: .ultraLight).tracking(3)`); the line; "Get started"
    (`.primaryPill`, full width, max 420).
  - When `!app.usesBundledTMDB && app.catalog == nil`, the TMDB token field and Verify (the existing `saveTMDB`
    logic) sit above it, and Get started is disabled.
- **`LibraryPicker`:**
  - The title (large, bold), the subtitle, and a `LazyVGrid` with 2 columns (compact) or 3 (regular) of
    `LibraryCard`, filled from `app.libraryChoices(putioName:includeFolders: true)`. `putioName` is read with
    `app.putio?.accountInfo().username` in a `.task(id: app.putio != nil)`.
  - The bottom button is "Start watching" when any card is added, else "Just browse for now". It sets
    `onboarded = true`.
- **`LibraryCard`:**
  - Glass rounded rectangle, the symbol in a circle, the name, then the line, or the detail with a green check when
    added. An `accessibilityIdentifier` of "library-<kind>".
  - Tap: put.io (when not added) → `PutioWebSignIn`; Plex (when not added) → `.sheet` `AddPlexView`; Jellyfin →
    `AddJellyfinView`; WebDAV → `AddWebDAVView()`; Folder → `.addFolderFlow(isPresented:)`.
  - Tapping an added put.io or Plex card does nothing (it's already there).

- [ ] **Step 1:** Write the files.
- [ ] **Step 2:** Build iOS and Catalyst.
- [ ] **Step 3: UI test** `App/UITests/WelcomeFlowUITests.swift`.

```swift
import XCTest

@MainActor
final class WelcomeFlowUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    func testWelcomeThenLibrariesThenTheApp() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoOnboarding"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Your movies and shows, from everywhere."].waitForExistence(timeout: 20))
        app.buttons["Get started"].tap()
        XCTAssertTrue(app.staticTexts["Where are your movies?"].waitForExistence(timeout: 10))
        for kind in ["putio", "plex", "jellyfin", "webdav", "folder"] {
            XCTAssertTrue(app.descendants(matching: .any)["library-\(kind)"].exists, kind)
        }
        // The demo put.io is connected: Start watching.
        let start = app.buttons["Start watching"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        XCTAssertTrue(app.buttons["Home"].waitForExistence(timeout: 20))
    }
}
```

- [ ] **Step 4:** Run the UI test: PASS. Take screenshots of both screens (iPhone) for the user.
- [ ] **Step 5:** Commit "Welcome flow on iPhone, iPad and Mac: a welcome, then add any library".

### Task 4: TVWelcomeFlow (Apple TV)

**Files:**
- Create: `App/tvOS/TVWelcomeFlow.swift`, which holds `TVWelcomeFlow`, `TVWelcomeScreen`, `TVLibraryPicker` and
  `TVLibraryCard`.
- Modify:
  - `App/tvOS/TVSignInView.swift`: pull its put.io code + QR body into `TVPutioCodeView` (used by `TVSignInView` and
    the put.io card);
  - `App/tvOS/TVRootView.swift`: show `TVWelcomeFlow` when `!app.isSignedIn || !welcomed || DemoMode.showsOnboarding`.
    `welcomed` is `@AppStorage("amdb.tv.welcomed")`, set to true at launch when `app.isSignedIn` and the demo
    onboarding isn't asked for.
- `DemoMode.showsOnboarding` must also work on tvOS: drop any iOS-only `#if` around it.

**Behaviour:**
- **The welcome screen:** a full-screen `PosterWall`, a 96 pt wordmark, the line, and "Get started" (`.tvPill`,
  focused first).
- **The picker:**
  - The title and subtitle, then one `HStack` of 4 `TVLibraryCard` (420×300 pt each) using the `.card` button style.
    Each has the symbol (64 pt), the name and the line or detail with a check.
  - put.io opens a `fullScreenCover` with `TVPutioCodeView`. Plex, Jellyfin and WebDAV open `TVAddPlexView`,
    `TVAddJellyfinView` and `TVAddWebDAVView` in `fullScreenCover`s.
  - "Start watching" is disabled until any card is added. It sets `welcomed = true`.
- [ ] **Step 1:** Write the files.
- [ ] **Step 2:** Build tvOS.
- [ ] **Step 3: UI test** `App/TVUITests/TVWelcomeFlowUITests.swift`: launch `-demo -demoOnboarding`, the line
  exists, press select on "Get started", "Where are your movies?" exists, the 4 `library-*` cards exist and
  `library-folder` doesn't, then focus "Start watching", select it, and the app shows. Use the remote helpers the
  existing TV UI tests use.
- [ ] **Step 4:** Run: PASS. Take TV screenshots.
- [ ] **Step 5:** Commit "Welcome flow on Apple TV".

### Task 5: Verify

- [ ] Package tests; iOS, tvOS and Catalyst builds; the existing UI tests that touch onboarding or sign-in still pass
  (`GetGateUITests`, `MediaServersUITests`).
- [ ] Screenshots of iPhone, iPad and Apple TV for the user. No TestFlight upload unless asked.
