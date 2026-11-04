# Search Sources File Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the six built-in torrent sources with a general recipe engine whose recipes come from
`search-sources.json` in the user's put.io, with identical results to build 47.

**Architecture:** AMDBCore gets a recipe model (`SourcesFile`), template and path helpers, and two generic
`SourceProvider`s (`RecipeProvider` for json/html, `TorznabProvider`). AMDBKit gets `SourcesFileLoader`, which finds,
downloads, validates and caches the file, and `AppModel` builds its `ReleaseAggregator` from the loaded recipes. The
old providers stay until parity tests prove the recipes match them, then they are deleted.

**Tech Stack:** Swift 6, Swift Testing, SwiftUI (iOS/iPadOS/Catalyst/tvOS), XcodeGen.

Spec: `docs/superpowers/specs/2026-11-03-search-sources-file-design.md`.

## Global Constraints

- No site-specific code or site names in the app binary; all sites live in the file.
- Nothing hidden: Settings shows the file and every loaded source; no file / broken file / failed source each say so.
- The file: `search-sources.json` in the top folder of put.io (`listFiles(parentID: 0)`), format `{"version": 1, "sources": [...]}`; unknown version or unknown recipe keys are errors.
- Read at launch/sign-in, on foreground at most once an hour, and on Reload; last good copy cached on the device.
- Recipe ids reuse `yts`, `eztv`, `apibay`, `knaben`, `torrentscsv`, `torrentgalaxy`.
- HTTPS only; at most 30 sources; answers over 5 MB cut off and reported.
- The user's file is `sources/search-sources.json` in the repo, outside every app target. Tests read it by path.
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Package tests: `cd AMDBCore && swift test`. App builds: iOS sim, tvOS sim, Catalyst (commands in Task 14).

## File Structure

| File | Responsibility |
|---|---|
| `AMDBCore/Sources/AMDBCore/Parsing/TextTools.swift` (new) | General text helpers moved out of `TorrentGalaxyPage`: `captures`, `plainText`, `decodeEntities`, `bytes`, `keywords`. |
| `AMDBCore/Sources/AMDBCore/Sources/SourcesFile.swift` (new) | The file and recipe model, strict decoding, validation, errors. |
| `AMDBCore/Sources/AMDBCore/Sources/RecipeTemplate.swift` (new) | `{variable|transform}` templates. |
| `AMDBCore/Sources/AMDBCore/Sources/JSONPicker.swift` (new) | Paths over decoded JSON (`a.b[]`, `[0]`, `parent.`). |
| `AMDBCore/Sources/AMDBCore/Sources/RecipeProvider.swift` (new) | `SourceProvider` for json and html recipes. |
| `AMDBCore/Sources/AMDBCore/Sources/TorznabProvider.swift` (new) | `SourceProvider` for torznab recipes. |
| `AMDBCore/Sources/AMDBCore/Safety/FileListInspector.swift` | Reads file lists with the release's recipe paths. |
| `AMDBCore/Sources/AMDBCore/Models/Media.swift` | `Release.fileList: FileListSource?` replaces `fileListURL`. |
| `AMDBCore/Sources/AMDBKit/SourcesFileLoader.swift` (new) | Find, download, validate, cache; status. |
| `AMDBCore/Sources/AMDBKit/AppModel.swift`, `AppSettings.swift`, `Watching.swift` | Providers from recipes; empty default sources; `noSources`. |
| `App/iOS/Settings/SettingsView.swift`, `App/tvOS/TVSettingsView.swift` | Search Sources page. |
| `sources/search-sources.json` (new) | The six recipes. |
| `scripts/check-no-sources.sh` (new) | Greps built binaries for site names. |

---

### Task 1: General text helpers

**Files:** Create `Parsing/TextTools.swift`; modify `Parsing/TorrentGalaxyPage.swift` to call it; test `Tests/AMDBCoreTests/TextToolsTests.swift`.

**Produces:** `enum TextTools { static func captures(_ pattern: String, in: String) -> [[String]]; static func plainText(_:) -> String; static func decodeEntities(_:) -> String; static func bytes(_ number: String, unit: String) -> Int64?; static func keywords(_:) -> String }` — the same bodies as today's `TorrentGalaxyPage` functions; `bytes` also accepts `bytes`/`byte` units as 1.

- [ ] Write `TextToolsTests` with today's `keywordsDropPunctuation` and `sizes` cases moved to `TextTools`, plus `plainText("<b>A&amp;B</b>  x") == "A&B x"`.
- [ ] Move the functions; `TorrentGalaxyPage` calls `TextTools`. Run `swift test` → all pass.
- [ ] Commit "Move general text helpers out of TorrentGalaxyPage".

### Task 2: Recipe model and validation

**Files:** Create `Sources/SourcesFile.swift`; test `Tests/AMDBCoreTests/SourcesFileTests.swift`.

**Produces:**
```swift
public struct SourcesFile: Sendable, Equatable { public var sources: [SourceRecipe]; public var problems: [SourceProblem] }
public struct SourceProblem: Sendable, Equatable { public var sourceID: String?; public var message: String }
public struct SourceRecipe: Sendable, Equatable, Identifiable {
    public var id: String; public var name: String; public var tag: String
    public var type: Kind  // .json, .html, .torznab
    public var kinds: Set<QueryKind>  // .movie, .episode, .season, .text
    public var needsIMDb: Bool
    public var requests: [RequestRecipe]; public var pages: PagesRecipe?
    public var results: String?; public var rows: RowsRecipe?
    public var fields: [String: FieldRecipe]; public var exclude: [ExcludeRule]
    public var match: MatchRule; public var parsed: ParsedRecipe?
    public var fileList: FileListRecipe?; public var detail: DetailRecipe?
    public var torznab: TorznabRecipe?
}
extension SourcesFile { public static func decode(_ data: Data) throws(SourcesFileError) -> SourcesFile }
public enum SourcesFileError: Error, Equatable { case notJSON(line: Int?), wrongVersion(Int?), notAnObject }
```
`decode` parses with `JSONSerialization` (to report unknown keys), checks `version == 1`, decodes each recipe on its own: a bad recipe becomes a `SourceProblem` and is left out; duplicate ids, `http:` URLs, more than 30 sources, unknown keys and missing required keys (`id`, `name`, `type`, a request for json/html, `rows` for html, `torznab` for torznab) are problems. Line numbers for `notJSON` come from the `NSJSONSerialization` error's index.

- [ ] Tests: good file of two recipes; wrong version; not JSON (line number); unknown key `"reslts"` → problem naming the source and key; `http://` → problem; duplicate id → second dropped; 31 sources → the extra dropped with a problem; defaults (`tag` = `name`, `kinds` = all, `match` = `.name`).
- [ ] Implement; `swift test --filter SourcesFileTests` passes. Commit.

### Task 3: Templates

**Files:** Create `Sources/RecipeTemplate.swift`; test `RecipeTemplateTests.swift`.

**Produces:** `struct RecipeTemplate { init(_ text: String); func render(_ values: [String: String], urlEncoded: Bool = false) -> String? }` — nil when a used variable is missing and has no `default:`. Transforms `keywords`, `upper`, `default:<text>`. `static func values(for query: MediaQuery, page: Int?) -> [String: String]` gives `query`, `title`, `imdb`, `imdbDigits`, `year`, `season`, `episode`, `page` (only those that exist).

- [ ] Tests: `{query}` for each `MediaQuery` case; `{imdbDigits}` from `tt11280740`; `{query|keywords}` = "Greys Anatomy S20E01"; `{type|upper|default:WEB}` with and without `type`; missing `{imdb}` → nil; URL encoding of spaces as `%20` in paths.
- [ ] Implement, pass, commit.

### Task 4: JSON paths

**Files:** Create `Sources/JSONPicker.swift`; test `JSONPickerTests.swift`.

**Produces:** `struct JSONItem { let value: Any; let parent: JSONItem? }`; `enum JSONPicker { static func items(_ root: Any, path: String?) -> [JSONItem]; static func string(_ item: JSONItem, _ path: String) -> String?; static func int64(_ item: JSONItem, _ path: String) -> Int64? }`. Path segments split on `.`; `name[]` flattens a list; `[0]` / `name[0]` index; `parent.` steps to the enclosing item. Numbers and numeric strings both convert; `null` is nil.

- [ ] Tests: `data.movies[].torrents[]` gives 3 items from a 2-movie fixture with parents; `parent.title`; `name[0]` on apibay file-list rows; string "523" → 523; missing → nil; top-level array with `results` nil.
- [ ] Implement, pass, commit.

### Task 5: JSON recipes, with parity for five sources

**Files:** Create `Sources/RecipeProvider.swift`, `sources/search-sources.json` (five json recipes); test `RecipeParityTests.swift`, `RecipeProviderTests.swift`.

**Produces:** `public struct RecipeProvider: SourceProvider { public init(recipe: SourceRecipe, transport: any HTTPTransport) }`; `id` = recipe id. Flow: skip when the query kind isn't in `kinds`, or `needsIMDb` and no id; pick the first request whose `when` matches; render URL, query, headers and body; for each page fetch, cut off at 5 MB (`AppError.tooLarge(service:)`, new case), pick results, build releases: name, hash (`Magnet.normalize`), link (magnet field, else built magnet, else `link`), size (bytes or `sizeText`), seeders, exclude rules, match rule (`name` → `ReleaseRelevance.matches`; `episodeFields` → EZTV's rule; `titleField` → YTS's rule, skipped by IMDb when `unlessIMDb`), parsed overrides, source tag `SourceTag(.direct, recipe.tag)`, `fileList` URL rendered from result fields. Pages stop at `max` or when a page has fewer than `stopBelow` results.

- [ ] Write `sources/search-sources.json` with apibay, yts, eztv, knaben, torrentscsv recipes matching the current providers exactly.
- [ ] Parity tests: for each of today's provider test fixtures and queries (Apibay, YTS, EZTV, Knaben, Torrents.csv tests), run the old provider and `RecipeProvider` with the loaded recipe on the same `StubTransport`; require equal `[Release]` and equal request method, URL path, query items and body. Plus: YTS by title (no IMDb, limit 20, title/year filter), EZTV with 3 pages of 100 then a short page.
- [ ] Implement until parity passes. Commit.

### Task 6: HTML recipes, with TorrentGalaxy parity

**Files:** Modify `RecipeProvider.swift`; add the torrentgalaxy recipe to `sources/search-sources.json`; tests in `RecipeParityTests.swift`.

`rows.split` splits the page; fields are regexes with `group`, `text`, `after`, `firstWithText`; size takes `group` and `unitGroup`. Rows without a hash get `detail` pages: URL rendered from the row's `detail` field (must start with `mustStartWith`), best seeded first, `limit`, `parallel`, `timeout`; `infoHash` regexes tried in order (a match goes through `decodeEntities` and `Magnet.infoHash(from:)` when it's a magnet, `Magnet.normalize` otherwise); `files` regex with name and size groups. `redirects: false` makes the provider use `URLSession.noRedirects`; that is passed in by the factory as a second transport (`init(recipe:transport:noRedirects:)`).

- [ ] Parity tests: every `TorrentGalaxyProviderTests` provider case (movie search with 3 detail pages, `detailLimit` 1 via recipe override, failing detail page, empty page, 503 error, episode and season relevance, merge by hash) run against both providers.
- [ ] Implement, pass, commit.

### Task 7: File lists from the recipe

**Files:** Modify `Models/Media.swift` (`Release.fileList: FileListSource?` with `url: URL, files: String?, name: String, size: String`), `Safety/FileListInspector.swift`, `ReleaseAggregator.swift:149`; tests `ReleaseSafetyTests`/`FileListInspectorTests` updated.

- [ ] Replace `fileListURL` with `fileList`; the inspector reads rows with `JSONPicker` using the paths; keep caching by URL. apibay's recipe has `fileList: {url: "https://apibay.org/f.php?id={id}", name: "name[0]", size: "size[0]"}`.
- [ ] Existing file-list tests pass with the new type. Commit.

### Task 8: Torznab

**Files:** Create `Sources/TorznabProvider.swift`; test `TorznabProviderTests.swift`.

Requests `{url}/api?apikey=…&t=movie&imdbid=tt…&cat=2000` (movies), `t=tvsearch&imdbid=&season=&ep=&cat=5000`, `t=search&q=` otherwise; parses RSS with `XMLParser` (`item/title`, `size`, `link`, `torznab:attr name=seeders|infohash|magneturl|size`); `name` match. An `error` element answer is an `AppError.http`-style failure with its description.

- [ ] Tests from a saved Prowlarr-shaped answer: movie request query items; tvsearch query items; releases with seeders, hash, magnet; error answer throws.
- [ ] Implement, pass, commit.

### Task 9: Loader

**Files:** Create `AMDBKit/SourcesFileLoader.swift`; test `AMDBKitTests/SourcesFileLoaderTests.swift`.

**Produces:** `@Observable @MainActor public final class SourcesFileLoader { public enum Status: Equatable { case notLoaded, noFile, loaded(count: Int, readAt: Date), failed(String) }; public private(set) var status; public private(set) var file: SourcesFile?; public init(store: UserDefaults, transport: any HTTPTransport); public func load(putio: (any PutioService)?, force: Bool, now: Date) async }`. Lists root, finds `search-sources.json` (exact name), downloads via `originalURL`, decodes; caches the raw bytes in `UserDefaults` key `amdb.searchSources`; on download or parse failure keeps the cached file and sets `.failed(message)`; no file → clears cache and `file = nil`; `force: false` skips when the last read was under an hour ago.

- [ ] Tests with `FakePutio`: no file; good file; broken file with cache kept; file removed; second call within an hour does nothing; `force` reads again.
- [ ] Implement, pass, commit.

### Task 10: App wiring

**Files:** `AppModel.swift`, `AppSettings.swift`, `Watching.swift`, `Services.swift` (`ServiceFactory.makeProvider` takes a `SourceRecipe`), tests `AppModelTests`, `SmartGet…` as needed.

- `AppSettings.defaults.sources` = `[]`; `SourceConfig` keeps `id`, `name`, `enabled` (`baseURL` decoded if present, unused). A recipe is searched unless a saved `SourceConfig` with its id is off.
- `AppModel` owns `sources: SourcesFileLoader`; loads at configure (after put.io), on foreground (existing foreground hook), and from Settings Reload; rebuilds the searcher when the file changes.
- `NoMatchReason.noSources: Bool`; message "No search sources are set up. Add search-sources.json to the top folder of your put.io." Smart Get and Versions show it when there are no recipes.

- [ ] Tests: no recipes → Get gives `noMatch` with `noSources`; a recipe switched off in settings isn't searched; old saved settings with six sources and base URLs still decode.
- [ ] Implement, pass, commit.

### Task 11: Settings UI

**Files:** `App/iOS/Settings/SettingsView.swift` (sources page + row value), `App/tvOS/TVSettingsView.swift`.

Page: status line ("6 sources from search-sources.json · read 2 min ago", "No search-sources.json in your put.io", or the error), Reload button, one toggle per recipe (from `app.sources.file`) bound to the saved enabled flag, problems listed under it; footer explains the file and where it goes. Row value: "N on" or "None".

- [ ] Build iOS and tvOS; check the page on the iPhone simulator in both states. Commit.

### Task 12: Delete the built-in sources

**Files:** delete the six `…Provider.swift` files and site parts of `TorrentGalaxyPage.swift`, `FileListInspector.apibayFiles`; convert the six provider test files to recipe tests (same expectations, `RecipeProvider` with the repo file); update `amdb-spike/main.swift` to read `sources/search-sources.json`.

- [ ] `swift test` passes; `grep -rn "apibay\|eztv\|knaben\|torrentgalaxy\|torrents-csv\|accel.li" AMDBCore/Sources App` finds nothing. Commit.

### Task 13: Binary check

**Files:** `scripts/check-no-sources.sh` — `strings` over every Mach-O in a built `.app` (and its extensions), fails on any of `apibay eztv knaben torrentgalaxy torrents-csv accel.li tgxtablerow`.

- [ ] Run on the iOS and tvOS Debug builds → passes. Commit.

### Task 14: Verify

- [ ] `cd AMDBCore && swift test` — all pass.
- [ ] `xcodegen generate -q`; iOS sim build (`-destination 'id=B7E3B86B-1BE1-499D-837D-873DDE63E8A8' -derivedDataPath build/dd`), tvOS sim build (`id=D0E30B12-E389-4F4B-9A7C-D53B37FCD4F5`, `build/dd-tv`), Catalyst build (`platform=macOS,variant=Mac Catalyst`, `CODE_SIGNING_ALLOWED=NO`, `build/dd-cat`) — all succeed.
- [ ] `scripts/check-no-sources.sh` on the iOS and tvOS apps.
- [ ] Simulator: Settings → Sources shows "No search-sources.json"; Versions on a title says no sources are set up. Don't tap Get.
- [ ] Clean `build/dd-tv` and `build/dd-cat` afterwards.
