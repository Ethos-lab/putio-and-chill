#!/bin/zsh
# Fails when a built app still contains a search site's name or address. The app has no sources of its own: they come
# from search-sources.json in the user's put.io. Usage: scripts/check-no-sources.sh path/to/App.app [more.app …]
set -u
patterns='apibay|piratebay|eztv|knaben|torrentgalaxy|torrents-csv|torrentscsv|accel\.li|tgxtablerow|1337x|rarbg|yify|nyaa\.si|limetorrent|torlock|kickass|rutracker|magnetdl|bitsearch|uindex|opentrackr|stealth\.si|torrent\.eu\.org|desync\.com|openbittorrent|/announce'
failed=0
for app in "$@"; do
  if [[ ! -d "$app" ]]; then echo "not found: $app"; failed=1; continue; fi
  hits=$(grep -railE "$patterns" "$app" 2>/dev/null)
  if [[ -n "$hits" ]]; then
    echo "✘ $app contains search site names:"
    for f in ${(f)hits}; do echo "   $f: $(grep -aoiE "$patterns" "$f" | sort -u | tr '\n' ' ')"; done
    failed=1
  else
    echo "✔ $app: no search site names"
  fi
done
exit $failed
