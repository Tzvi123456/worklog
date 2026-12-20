#!/bin/bash
# Release Worklog: makes the installer that other people download, and publishes it so that
# installed copies offer it as an update. Double-click this file to run it.
#
#   1. Runs the tests.
#   2. Builds, signs with your Developer ID, and has Apple notarize the app and the dmg.
#   3. Signs the dmg for the updater and writes appcast.xml (the list installed copies read).
#   4. Shows what will be published and asks. Only then does it create release v<version> in your
#      public repository, using the GitHub command-line tool (gh) if you have it.
# Nothing is published before you say yes. One-time setup: "Releasing" in README.md.
set -u
cd "$(dirname "$0")"

finish() { echo; echo "RESULT: $2"; echo; read -r -p "Press Return to close. " _; exit "$1"; }
info() { sed -n "s/.*static let $1 = \"\(.*\)\".*/\1/p" Sources/WorklogCore/Version.swift | head -1; }

VERSION="$(info version)"
REPO="$(info updatesRepo)"
echo "Release Worklog $VERSION"
echo "Public repository: ${REPO:-not set}"
echo
[ -n "$REPO" ] || finish 1 "STOPPED: no public repository is set. Run \"Set Up Updates.command\" first."

echo "1. Running the tests…"
./build.sh test || finish 1 "STOPPED at step 1: a test failed. Nothing was built or published."
echo
echo "2–3. Building, notarizing and signing (Apple's check usually takes a few minutes)…"
./build.sh release || finish 1 "STOPPED: the release build failed (see above). Nothing was published."
echo

DMG="dist/release/Worklog-$VERSION.dmg"
CAST="dist/release/appcast.xml"
[ -f "$DMG" ] && [ -f "$CAST" ] || finish 1 "STOPPED: $DMG or $CAST is missing. Nothing was published."

echo "4. Ready to publish as release v$VERSION of https://github.com/$REPO :"
ls -lh "$DMG" "$CAST" | awk '{print "     " $5 "  " $9}'
echo
read -r -p "Publish it now? Type y and press Return: " ANSWER
if [ "$ANSWER" != "y" ] && [ "$ANSWER" != "Y" ]; then
    finish 0 "NOT PUBLISHED. The two files are in dist/release/ if you want to upload them yourself."
fi

if command -v gh >/dev/null 2>&1; then
    NOTES="$(awk -v v="## $VERSION" '$0 == v {on = 1; next} /^## / {on = 0} on' CHANGELOG.md)"
    if gh release create "v$VERSION" "$DMG" "$CAST" --repo "$REPO" --title "Worklog $VERSION" --notes "${NOTES:-Worklog $VERSION}"; then
        finish 0 "DONE. Published: https://github.com/$REPO/releases/tag/v$VERSION"
    fi
    finish 1 "STOPPED: gh could not create the release (see above). The files are in dist/release/."
fi
echo "The GitHub command-line tool (gh) isn't installed, so publish it in the browser:"
echo "   1. Open https://github.com/$REPO/releases/new"
echo "   2. Tag: v$VERSION     Title: Worklog $VERSION"
echo "   3. Attach both files from dist/release/ (the dmg and appcast.xml), then Publish release."
echo "The tag must be exactly v$VERSION: the download address inside appcast.xml uses it."
open dist/release 2>/dev/null
finish 0 "READY. Upload the two files as described above."
