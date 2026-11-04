# Search sources from a file in put.io — design

Date: 2026-11-03 · Status: approved in conversation, awaiting review of this document

## Goal

The app ships with no torrent sites in it. Every search source is described in a file the user keeps in their own
put.io, and the app reads it from there. Sources work exactly as they do in build 47, including Knaben and
TorrentGalaxy, which the user named as very important.

Why: external TestFlight goes through Beta App Review. Today's build has six sites built in (apibay, YTS, EZTV,
Knaben, TorrentGalaxy, Torrents.csv), which rules 5.2.2 and 5.2.3 reject. With this change the app is a general
search client for the user's own put.io, like qBittorrent remotes that are on TestFlight and the App Store.

## Rules this design has to keep

- **No site-specific code or site names in the app binary.** The app only contains a general recipe engine. The
  sites, their addresses and how to read their answers are all in the file. Keeping today's provider code and only
  moving the URLs out would be a dormant hidden feature (rule 2.3.1) and is not allowed.
- **Nothing hidden.** Settings shows the sources file and every source loaded from it. The review notes say how it
  works (see the end of this document).
- **No silent failures** (the "Get says why" rule): no file, a broken file, or a source that failed each say so,
  in Settings and in Get / Versions.
- **Same results as build 47.** The six recipes have to produce the same releases as today's providers on the
  saved test pages before any provider is deleted.

## The file

- Name `search-sources.json`, in the top folder of the user's put.io. The name doesn't mention the app, so it
  survives the planned rename.
- The app finds it by listing the top folder (`listFiles(parentID: 0)`), not with put.io search, which lags behind
  uploads. It downloads it from the file's download URL (`originalURL(fileID:)`).
- Format: JSON, `{"version": 1, "sources": [ … ]}`. An unknown `version` is an error. Unknown keys in a recipe are an
  error too, so a typo doesn't get ignored without anyone noticing.
- When it's read:
  - after put.io sign-in and at launch;
  - when the app comes back to the foreground, at most once an hour;
  - when the user taps Reload in Settings.
- The last good copy is saved on the device, so searches work when put.io is slow or briefly down.
- What happens in each case:

  | Situation | What the app does |
  |---|---|
  | No file in put.io | No sources. Settings and Get / Versions say so. |
  | File deleted after it was read | Sources removed at the next read. |
  | File can't be parsed | The last good copy is kept, and Settings shows the error with its line number. |
  | One recipe is invalid | Only that source is dropped. Its error shows next to its name. |

- The user's own file for the six current sources lives in the repo at `sources/search-sources.json`. It's not part
  of any app target. The user uploads it to put.io once, through put.io's website.

## Recipes

Every recipe has:

| Key | Meaning |
|---|---|
| `id` | Unique. The current ids (`yts`, `eztv`, `apibay`, `knaben`, `torrentscsv`, `torrentgalaxy`) are reused, so on/off switches saved in Settings carry over. |
| `name` | Shown in Settings ("The Pirate Bay (apibay)"). |
| `tag` | The short source tag in Versions ("TPB", "YTS" …). Default: `name`. |
| `type` | `json`, `html` or `torznab`. |
| `kinds` | Which searches it answers: `movie`, `episode`, `season`, `text`. Default: all. |
| `needsIMDb` | Skip the search when the title has no IMDb id (EZTV). |

### Templates

URLs, query parameters, POST bodies, headers and built names use `{variable}` or `{variable|transform|…}`.

- **Variables:**
  - `query`: today's `MediaQuery.searchText`;
  - `title`: `MediaQuery.searchTitle`;
  - `imdb`, and `imdbDigits` (the IMDb id without `tt`);
  - `year`, `season`, `episode`, `page`;
  - in names and file-list URLs, any field of the result.
- **Transforms:**
  - `keywords`: the TorrentGalaxy clean-up (apostrophes removed, other punctuation becomes spaces);
  - `upper`, and `default:<text>`.
  - Values are URL-encoded where they go into a URL.

### Request

- `request` holds `method` (`GET` or `POST`), `url`, `query` (parameter → template), `body` (a JSON value with
  templates, for POST), `headers`, `timeout`, and `redirects: false`. TorrentGalaxy needs `redirects: false` because
  it sometimes redirects detail pages to its home page.
- `request` can instead be a list of requests, each with a `when` (`hasIMDb: true/false`). The first one that matches
  is used. YTS asks by IMDb id with limit 5 when there is one, and by title with limit 20 otherwise.
- `pages`: `{param, from, max, stopBelow}`. EZTV asks for up to 3 pages of 100 and stops at a short page.

### Reading JSON answers (`type: json`)

- **`results`:** a path to the list of results. `a.b[]` steps into a list; `data.movies[].torrents[]` gives one
  result per torrent. Fields use paths relative to the result, and `parent.` reaches the enclosing item, so a YTS
  torrent can use `parent.title`.
- **`fields`:**
  - `name` (a path, or a `template` to build one: YTS builds `{parent.title} ({parent.year}) [{quality}] [{type|upper|default:WEB}] [YTS]`);
  - `infoHash`, `magnet`, `link`;
  - `size` (bytes, or text like "3.1 GB" with `"sizeText": true`);
  - `seeders`, `leechers`;
  - `season`, `episode`, `category`, `id`.
  Numbers given as strings are accepted, as `LossyInt64` does today.
- **The link put.io gets:** the magnet field if present, else a magnet built from the hash, else `link`. A result
  with none of these is dropped. These are today's rules.
- **`exclude`:** rules that drop results.
  - `{field, equals}`: apibay's `id` "0" and its all-zero hash;
  - `{field, between: [300, 499]}`: apibay's program and game categories;
  - `{field, in: […]}`: TorrentGalaxy's skipped categories.
- **`match`:** how results are checked against the search.
  - `name` (the default): parse the release name and apply `ReleaseRelevance.matches`, as five of today's providers
    do.
  - `episodeFields`: use the result's `season` and `episode` fields, falling back to the parsed name, with EZTV's
    season-pack rule.
  - `titleField`: compare a `title` field and a `year` field (±1) with the movie asked for. With `unlessIMDb: true`
    the check is skipped when the search was by IMDb id. This is YTS.
- **`parsed`:** overrides on the parsed release.
  - `title`: a path;
  - `codec`: a field plus a value map, so YTS's `x265` gives `H.265` and anything else `H.264`.
- **`fileList`:** `{url, files, name, size}` for releases whose file list is read later. apibay's `f.php?id={id}`
  becomes this. `FileListInspector` stops knowing apibay's format and reads it with the recipe's paths.

### Reading web pages (`type: html`)

This covers TorrentGalaxy. Its parser today is entirely regular expressions (`TorrentGalaxyPage`), and those move
into the recipe unchanged.

- `rows`: `{split}`, a marker each result row starts with (`<div class="tgxtablerow"`).
- `fields`: each one is `{regex, group, text, after}`.
  - `text: true` removes tags, decodes entities and collapses whitespace, as `plainText` does now.
  - `after: "name"` searches only after the name's match, so a size inside a title isn't taken for the torrent's.
  - `firstWithText` picks the first link that has text, as the name rule does today.
  - Size takes two groups, the number and the unit.
- `detail`: a follow-up page for results without a hash.
  - `{url, mustStartWith, limit, parallel, timeout}`: TorrentGalaxy reads 8 pages, 4 at a time, 5 seconds each, from
    the most seeded down.
  - `infoHash`: a list of regexes tried in order: the "Info Hash" field, then the Magnet button.
  - `files`: `{regex, name, size}`. The files feed the fake-release check, as now.
- `exclude`, `match` and `parsed` work as in JSON recipes.

### Torznab (`type: torznab`)

`{url, apiKey, categories: {movie: [2000], tv: [5000]}}`, the standard Prowlarr and Jackett API.

- Searches:
  - movies use `t=movie&imdbid=`;
  - episodes and seasons use `t=tvsearch&imdbid=&season=&ep=`;
  - everything else uses `t=search&q=`;
  - a title without an IMDb id is searched by name (`q=`, and `year=` for movies).
- Results need a magnet link or an info-hash. A plain download link points at the user's own server, which put.io
  can't reach, so those results are left out.
- Results come from the RSS answer (`title`, `size`, and the `torznab:attr` values `seeders`, `infohash` and
  `magneturl`), with the `name` match.
- This lets the user add a Prowlarr behind a VPN later as one more entry.

### Limits

These apply to every source. A broken or slow recipe stops only its own source.

- HTTPS only; `http:` addresses are an error in the recipe.
- At most 30 sources.
- Answers over 5 MB are cut off and reported.
- Every source has its own deadline, the same search time limit as today.

## How it fits the app

New, in AMDBCore (each piece has its own tests):

| Unit | Job |
|---|---|
| `SourcesFile` | The `Codable` file and recipe model, validation, and errors that point at the source and key. |
| `RecipeTemplate` | Variables and transforms. |
| `JSONPicker` | The path language for `results` and `fields`. |
| `HTMLPicker` | Rows, regex fields and text clean-up. The general helpers move out of `TorrentGalaxyPage`: `plainText`, `decodeEntities`, `bytes` and `captures`. |
| `RecipeProvider` | A `SourceProvider` for `json` and `html` recipes, including pages, detail pages and file-list URLs. |
| `TorznabProvider` | A `SourceProvider` for `torznab` recipes. |
| `SourcesFileLoader` | (AMDBKit) Finds, downloads, validates and caches the file. It publishes a status of no file, loaded (N sources, read at …), or error. |

Changed:

- **`ServiceFactory.makeProvider`** builds providers from the loaded recipes, not from a switch on six ids.
- **`AppSettings.defaults.sources`** becomes empty. Saved `SourceConfig`s keep only their on/off value. Their saved
  `baseURL` is no longer used.
- **`FileListInspector`** reads file lists with the recipe's paths instead of `apibayFiles`.
- **`NoMatchReason`** gets a `noSources` case. Get, Smart Get and Versions show "No search sources are set up. Add
  search-sources.json to your put.io." This replaces "No match".
- **Settings, iOS and tvOS:** a "Search Sources" section.
  - When the file is loaded, it shows the file's status ("6 sources from search-sources.json · read 2 min ago",
    or the error), a Reload button, and an on/off switch per source with its last error.
  - When there's no file, it shows a short explanation of the file and where it goes.

Deleted after parity passes:

- the six `…Provider.swift` files;
- the site-specific parts of `TorrentGalaxyPage`;
- `apibayFiles`;
- the six default `SourceConfig`s;
- the providers in `amdb-spike`, which reads the repo's sources file instead.

A test also checks that no source name or host appears in the built app: it greps the built binaries for
`apibay`, `eztv`, `knaben`, `torrentgalaxy`, `torrents-csv`, `accel.li` and `tgxtablerow`. Short ids like `yts`
are left out because they appear inside ordinary words ("bytes").

## Testing

1. **Parity first.** While the old providers still exist, run every saved fixture (search pages, detail pages, JSON
   answers, file lists) through both the old provider and the recipe engine with `sources/search-sources.json`.
   Require identical releases, compared field by field: name, link, hash, size, seeders, parsed values, source tag,
   files, file-list URL.
2. Then the existing provider tests are moved onto the recipes, and the providers are deleted.
3. Engine unit tests:
   - every template transform;
   - path cases (nested lists, `parent.`, missing keys, numbers as strings);
   - HTML `after` and `firstWithText`;
   - detail limits and order;
   - Torznab XML;
   - every validation error;
   - the 5 MB cut-off.
4. Loader tests with a fake put.io:
   - no file;
   - a good file;
   - a broken file with a good copy cached;
   - the file deleted;
   - foreground refresh at most once an hour.
5. UI: Settings states and the `noSources` message, checked on the iPhone simulator. Get is not tapped there.
6. Package tests, iOS, tvOS and Catalyst builds, and the binary-string check, before any TestFlight build.

## Review notes (draft)

> Putio & Chill is a player and organizer for the user's own put.io account. It plays what's in the account,
> tracks progress, and shows TMDB information. It can also send links to the user's put.io from search sources the
> user configures in a file named search-sources.json in their own put.io (Settings → Search Sources shows it). The
> app includes no sources. The demo account has none set up.

## Not in this design

- Renaming the app away from "put.io" (rule 5.2.1), which is needed before external review. It's a separate small
  change.
- Creating the external TestFlight group and the Beta App Information, and submitting the build (only when the user
  asks).
- The put.io test account for review, which the user creates.
- Setting up Prowlarr or a VPN.
- Chill Player, which stays as it is.
