#!/bin/bash
# Publish to GitHub: saves the code in this folder as a commit and pushes it to the repository
# this folder came from. Double-click this file to run it.
#
# - It first builds the code and runs the tests. If either fails, nothing is saved or pushed.
# - It shows exactly which files will be published and asks before going on.
# - Recorded data, exports, builds and logs are never included (see .gitignore).
# It uses this Mac's own GitHub sign-in.
set -u
cd "$(dirname "$0")"

finish() { echo; echo "RESULT: $2"; echo; read -r -p "Press Return to close. " _; exit "$1"; }

echo "Publish to GitHub"
echo "Repository: $(git remote get-url origin 2>/dev/null || echo 'none')"
echo "Branch:     $(git rev-parse --abbrev-ref HEAD 2>/dev/null)"
echo
git remote get-url origin >/dev/null 2>&1 || finish 1 "STOPPED: this folder has no GitHub repository (no 'origin' remote)."

# Same SDK choice as build.sh (only matters on a Mac without the full Xcode).
if ! xcodebuild -version >/dev/null 2>&1; then
    for sdk in /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk; do
        if [ -d "$sdk" ]; then export SDKROOT="$sdk"; break; fi
    done
fi

echo "1. Building…"
swift build -c release || finish 1 "STOPPED at step 1: the build failed. Nothing was published."
echo
echo "2. Running the tests…"
./build.sh test || finish 1 "STOPPED at step 2: a test failed. Nothing was published."
echo

echo "3. Changes since the last commit:"
git add -A
if git diff --cached --quiet; then
    echo "   None."
else
    git status --short
    echo
    read -r -p "Publish these files? Type y and press Return: " ANSWER
    if [ "$ANSWER" != "y" ] && [ "$ANSWER" != "Y" ]; then
        git reset -q
        finish 1 "STOPPED: you chose not to publish. Nothing was saved or pushed."
    fi
    VERSION="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/WorklogCore/Version.swift | head -1)"
    read -r -p "A few words about this change (or just press Return): " NOTE
    git commit -q -m "${NOTE:-Worklog $VERSION}" || finish 1 "STOPPED: could not save the commit."
    echo "   Saved: $(git log --oneline -1)"
fi
echo

echo "4. Pushing…"
git push origin HEAD || finish 1 "STOPPED at step 4: the push failed (see above). The commit is saved on this Mac; run this again to retry."
finish 0 "DONE. GitHub now has: $(git log --oneline -1)"
