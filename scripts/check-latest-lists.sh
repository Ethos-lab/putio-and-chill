#!/bin/zsh
# Reads the real MyMoviz pages the Latest Movies / Latest Shows rows come from and checks the app still reads them
# the way it expects. Exit 1 means the layout changed (the app falls back, but the parser needs teaching) or the
# site is down. Run before each TestFlight upload.
cd "${0:A:h}/../AMDBCore" || exit 1
LIVE_LATEST=1 swift test --filter MyMovizLiveTests 2>&1 | grep -E "MYMOVIZ|✘|Test run with"
exit ${pipestatus[1]}
