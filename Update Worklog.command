#!/bin/bash
# Update Worklog: builds the code in this folder, runs the tests and, only if both pass,
# installs the new build over /Applications/Worklog.app. Double-click this file to run it.
#
# - If the build or a test fails, nothing is installed and the app you have keeps running.
# - A copy of the app that is installed now is kept in dist/ first, so you can put it back.
# - Everything printed here is also saved to update-log.txt in this folder.
# It changes no Worklog data (your logs, notes and settings are not touched).
set -u
cd "$(dirname "$0")"
exec > >(tee "update-log.txt") 2>&1

finish() { echo; echo "RESULT: $2"; echo; read -r -p "Press Return to close. " _; exit "$1"; }

echo "Update Worklog   $(date '+%Y-%m-%d %H:%M:%S %z')"
echo "Folder: $(pwd)"
echo

# Same SDK choice as build.sh (only matters on a Mac without the full Xcode).
if ! xcodebuild -version >/dev/null 2>&1; then
    for sdk in /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk; do
        if [ -d "$sdk" ]; then export SDKROOT="$sdk"; break; fi
    done
fi

echo "1. Building (this can take a few minutes)…"
if ! swift build -c release; then
    finish 1 "STOPPED at step 1: the build failed. Nothing was installed."
fi
echo

echo "2. Running the tests…"
if ! ./build.sh test; then
    finish 1 "STOPPED at step 2: a test failed. Nothing was installed."
fi
echo

echo "3. Keeping a copy of the app that is installed now…"
if [ -d /Applications/Worklog.app ]; then
    KEEP="dist/Worklog-before-update-$(date +%Y-%m-%d_%H%M%S).app"
    mkdir -p dist
    if cp -R /Applications/Worklog.app "$KEEP"; then
        echo "   Kept: $KEEP"
    else
        finish 1 "STOPPED at step 3: could not copy the installed app. Nothing was installed."
    fi
else
    echo "   No app in /Applications yet."
fi
echo

echo "4. Installing…"
if ! ./build.sh install; then
    finish 1 "STOPPED at step 4: installing failed. See the lines above."
fi
echo
echo "Agent helper now installed: $(/Applications/Worklog.app/Contents/Helpers/WorklogMCP --version 2>&1 | head -1)"
finish 0 "DONE. Quit Claude (Cmd+Q) and open it again, so it starts the new Worklog helper."
