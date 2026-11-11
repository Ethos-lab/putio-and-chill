# iPhone Duo Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the iPhone/iPad app look native on iPhone Duo (Apple's foldable, iOS 27.1+) closed, open and half-folded, following the approved mockups: https://claude.ai/artifact/KhdWo15LR6oSENQ6SFQNY5 (boards "Open · Home", "Open · Show page", "Open · Player", "Half-folded · Player", "Closed · Home").

**Architecture:** Branch on what the system reports, never on device model or idiom: `@Environment(\.toolbarVerticalEdge)` (iOS 27.1; non-nil when the system puts bars down a side) switches the custom tab bar to a vertical side rail; `GeometryProxy.reservedRegions(kind: .division)` (iOS 27.1) tells where the fold divides the screen so text and buttons stay on one side; `onHingeChange` (iOS 27.1, `DeviceHinge.Status` closed / partiallyOpen / fullyOpen) drives the half-folded player. All behind `if #available(iOS 27.1, *)`; the deployment target stays iOS 18. Layout choices otherwise use size class and available size.

**Tech Stack:** Swift 6, SwiftUI, Xcode 27.2 (iOS 27.2 SDK — the full-screen tier), simulator "iPhone Duo" (UDID 40228EA9-9F8B-4F94-AE49-13EE39D4225F, stored on the SSD), Device MCP `fold` tool for poses.

## Global Constraints

- Build with the iOS 27.2 SDK (Xcode 27.2 is the selected Xcode). Deployment target stays iOS 18.0; every iOS 27.1 API is behind `#available(iOS 27.1, *)` with the current behaviour as the fallback.
- Never branch on `userInterfaceIdiom`, device model, `UIScreen.main`, `UIDevice.current.orientation` or fixed screen sizes. Use the system signals above, size classes and available size.
- On every device that isn't an iPhone Duo (iPhone 17, iPads, Mac Catalyst) the app must look and behave exactly as today. `toolbarVerticalEdge` is nil there; verify with screenshots.
- Backgrounds and artwork bleed under every safe-area edge, including the status-bar strip; text and controls stay inside the safe area and off the fold (`reservedRegions(kind: .division)`).
- Side rail (when `toolbarVerticalEdge != nil`), on that edge, below the status bar: glass capsule, top to bottom — profile avatar (ProfileButton behaviour), divider, the tabs (icon + small label, selected = filled glass), the library-update and transfer pills when active, divider, Settings. Same tabs as today (`AppTab.allCases`). 44 pt minimum touch targets. Accessibility labels as today.
- Player: when a side rail would show, transport and options run down the trailing side (back 10 s, play/pause, forward 10 s, subtitles, audio, Picture in Picture, AirPlay, speed, next episode); progress bar along the bottom; title top-left. Half-folded with a horizontal fold (tabletop): video in the top region, controls in the bottom region (title, progress, big transport, Subtitles / Audio / Episodes / AirPlay, Up next).
- Player orientation lock: compact width → landscape only (today's iPhone behaviour); otherwise all orientations. No `userInterfaceIdiom`.
- Simulators: only "iPhone Duo" (40228EA9…), "iPhone 17" and iPads — NEVER "iPhone 17 Pro Max" (the user's real data) — via xcodebuild/simctl and Device MCP with the device selected explicitly by UDID (`select_device` first; never Device MCP's default device, which can be a real phone). Shut simulators down after.
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`; never commit secrets.
- Builds: `cd ~/Downloads/chill-ipad && xcodegen generate -q && xcodebuild build -project AMDB.xcodeproj -scheme AMDB -destination 'generic/platform=iOS Simulator' -derivedDataPath build/dd ARCHS=arm64 ONLY_ACTIVE_ARCH=YES`; install with `xcrun simctl install <udid> build/dd/Build/Products/Debug-iphonesimulator/AMDB.app`; demo launch `xcrun simctl launch <udid> app.amdb.ios -demo [-demoScreen show|player|player-episode]`; screenshots `xcrun simctl io <udid> screenshot --display=<1 outer | 3 inner>`. `cd AMDBCore && swift test` must still pass.

---

### Task 1: Side rail, full-bleed backgrounds, player orientation

**Files:** Create `App/iOS/Shell/SideRail.swift`; modify `App/iOS/Shell/MainView.swift`, `App/iOS/Shell/GlassTabBar.swift` (share pills/buttons with the rail; make `LibraryUpdatePill`/`TransferPill` usable from SideRail), `App/iOS/Home/HomeView.swift` + `App/SharedUI/AmbientBackground.swift` (artwork/ambient background ignore all safe-area edges), `App/iOS/Player/PlayerViewController.swift:118-122` (orientation by size class).

- [ ] Add `SideRail` (layout per Global Constraints) and a small `DuoLayout` helper: `sideRailEdge: HorizontalEdge?` read from `toolbarVerticalEdge` on iOS 27.1+, nil otherwise.
- [ ] MainView: when `sideRailEdge != nil`, show `SideRail` on that edge instead of `PhoneTabBar`/`GlassTabBar` and `PhoneStatusButtons`, and inset tab content on that edge by the rail's width so nothing hides under it (`.safeAreaInset(edge: .trailing/.leading)`).
- [ ] Hero/backdrop images and the ambient background extend under all safe-area edges (today only `.top`), text stays in the safe area.
- [ ] Player orientation: compact width → landscape, else all.
- [ ] Verify on iPhone Duo closed (display 1) and open (display 3), and on iPhone 17 + an iPad that nothing changed; save screenshots to `.superpowers/sdd/duo-shots/task1-*`. Commit "iPhone Duo: side rail, artwork under the status bar".

### Task 2: Home on the open screen

**Files:** `App/iOS/Home/HeroCarousel.swift`, `App/iOS/Home/HomeView.swift`.

- [ ] When the screen is wider than tall and regular width (open), the hero is about 70% of the height so Continue Watching shows below it.
- [ ] Hero text and buttons stay in the leading division region from `reservedRegions(kind: .division)` (iOS 27.1+; fallback: max width 420 on wide screens), never across the fold.
- [ ] Closed (compact): "Get & Watch" never wraps (one line; buttons share the row by priority).
- [ ] Verify open/closed + iPad/iPhone 17 unchanged; screenshots `task2-*`. Commit "iPhone Duo: Home keeps clear of the fold and shows the next row".

### Task 3: Show page in two panes

**Files:** `App/iOS/Title/TitleView.swift` (+ the episode list component it uses).

- [ ] When the leading and trailing division regions are both at least ~380 pt wide (open, landscape), lay out two panes: leading = artwork, logo/title, meta, overview, Resume/Play/Get and the action buttons; trailing = season chips + episodes (movies: the trailing pane holds cast, versions/details that today sit below). Otherwise today's single column.
- [ ] Verify with `-demoScreen show` open/closed + iPad unchanged; screenshots `task3-*`. Commit "iPhone Duo: show page in two panes when open".

### Task 4: Player — side controls open, controls below the fold half-folded

**Files:** `App/iOS/Player/PlayerControls.swift`, `App/iOS/Player/PlayerScreen.swift`.

- [ ] Open (side rail edge non-nil, regular width): transport + options down the trailing side, progress along the bottom, title top-left (mockup "Open · Player").
- [ ] Half-folded with a horizontal fold (`onHingeChange` status `.partiallyOpen` and the division region splits top/bottom): video fitted in the top region, controls in the bottom region (mockup "Half-folded"). Back to the normal layout when the hinge opens fully or closes.
- [ ] Netflix-style reflection (user request 2026-11-10): in that half-folded layout, the bottom region shows the live video mirrored upside-down (as if reflected on a glossy table), blurred (~14 pt), saturated slightly, about 50% strong at the fold and fading out by ~85% of the region, under a dark scrim so the controls stay readable (4.5:1 text contrast). Use the same player as a second, flipped layer (a second `AVPlayerLayer` on the same `AVPlayer`; for the built-in player, its own equivalent — or a low-rate (~5 fps) frame snapshot if it has no second-layer option), so it costs no extra decoding. The control tiles get a soft glassy glow (top-edge highlight) whose strength follows the hinge angle (stronger when more closed toward 90°; from `UIHinge.angle` via `UIHingeInteraction`, radians, iOS 27.1). Off with Reduce Transparency (plain dark background) and when Low Power Mode is on.
- [ ] Verify with Device MCP `fold` (select the iPhone Duo by UDID first) in all poses, `-demoScreen player` and `player-episode`; iPhone 17 + iPad player unchanged; screenshots `task4-*`. Commit "iPhone Duo: player controls on the side, and below the fold when half-folded".
