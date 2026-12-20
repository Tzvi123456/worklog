#!/bin/bash
# Set Up Updates: one-time setup so Worklog can update itself. Double-click this file to run it.
#
# What it does:
#   1. Makes the key that your releases are signed with. The private half is stored in this Mac's
#      keychain and never leaves it; the public half is written into the app.
#   2. Asks for the public GitHub repository people will download releases from (normally this
#      one), and writes it into the app.
# Both go into Sources/WorklogCore/Version.swift. Nothing is uploaded and nothing is installed.
#
# Keep a backup of the private key (step 3 below shows how). If it is lost, copies of Worklog
# that people already installed can no longer be updated.
set -u
cd "$(dirname "$0")"
INFO="Sources/WorklogCore/Version.swift"

finish() { echo; echo "RESULT: $2"; echo; read -r -p "Press Return to close. " _; exit "$1"; }

echo "Set Up Updates"
echo "=============="
echo
echo "1. Getting the updater's tools (needs the network the first time)…"
swift package resolve || finish 1 "STOPPED: could not download the packages. Nothing was changed."
KEYS="$(find .build/artifacts -name generate_keys -type f 2>/dev/null | head -1)"
[ -n "$KEYS" ] || finish 1 "STOPPED: Sparkle's generate_keys tool was not found under .build/artifacts. Nothing was changed."
echo

echo "2. The signing key (macOS may ask to use your keychain; allow it)…"
"$KEYS" >/dev/null || finish 1 "STOPPED: could not create or read the signing key. Nothing was changed."
KEY="$("$KEYS" -p)"
[ -n "$KEY" ] || finish 1 "STOPPED: could not read the public key. Nothing was changed."
echo "   Public key: $KEY"
echo

OLD="$(sed -n 's/.*static let updatesRepo = "\(.*\)".*/\1/p' "$INFO" | head -1)"
# Nothing set yet: offer the repository this folder is pushed to.
if [ -z "$OLD" ]; then
    OLD="$(git remote get-url origin 2>/dev/null | sed -e 's|.*github\.com[:/]||' -e 's|\.git$||')"
fi
echo "3. The public GitHub repository for downloads, as owner/name. Press Return to use the one shown."
read -r -p "   Repository${OLD:+ [$OLD]}: " REPO
REPO="${REPO:-$OLD}"
case "$REPO" in
    */*) ;;
    *) finish 1 "STOPPED: \"$REPO\" is not in the form owner/name. Nothing was changed." ;;
esac
case "$REPO" in
    *[!A-Za-z0-9._/-]*) finish 1 "STOPPED: \"$REPO\" has characters a repository name can't have. Nothing was changed." ;;
esac

sed -i '' "s|static let updatesRepo = \".*\"|static let updatesRepo = \"$REPO\"|; s|static let updatesKey = \".*\"|static let updatesKey = \"$KEY\"|" "$INFO" \
    || finish 1 "STOPPED: could not write $INFO."
grep -q "updatesRepo = \"$REPO\"" "$INFO" && grep -q "updatesKey = \"$KEY\"" "$INFO" \
    || finish 1 "STOPPED: $INFO was not updated as expected. Check it by hand."
echo
echo "   Written to $INFO:"
grep -n "updatesRepo\|updatesKey" "$INFO" | sed 's/^/     /'
echo
echo "To back up the private key (do this once, and keep the file somewhere safe and private):"
echo "   \"$KEYS\" -x ~/Desktop/worklog-update-key.txt"
finish 0 "DONE. Next: double-click \"Update Worklog.command\", then \"Release Worklog.command\" when you are ready to publish."
