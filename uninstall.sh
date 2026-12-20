#!/bin/bash
# Removes Worklog completely: the app, its login item, permissions, preferences and (unless
# --keep-data) all recorded data. The app and the data folder go to the Trash, so nothing is
# gone for good until you empty it.
#
#   ./uninstall.sh              remove everything
#   ./uninstall.sh --keep-data  keep ~/Library/Application Support/Worklog (logs, screenshots, edits)
set -u
APP="/Applications/Worklog.app"
DATA="$HOME/Library/Application Support/Worklog"
ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null || echo local.worklog.app)"
STAMP="$(date +%Y%m%d-%H%M%S)"

to_trash() {  # move $1 to the Trash under the name $2
    [ -e "$1" ] || return 0
    mv "$1" "$HOME/.Trash/$2 (removed $STAMP)" && echo "Moved to Trash: $1"
}

# 1. Quit Worklog and stop it opening at login.
pkill -x Worklog 2>/dev/null
[ -x "$APP/Contents/MacOS/Worklog" ] && "$APP/Contents/MacOS/Worklog" --unregister

# 2. Forget the privacy permissions (Accessibility, Screen Recording, Automation).
tccutil reset All "$ID" >/dev/null 2>&1

# 3. Preferences and window state.
defaults delete "$ID" >/dev/null 2>&1
rm -f "$HOME/Library/Preferences/$ID.plist"
rm -rf "$HOME/Library/Saved Application State/$ID.savedState" \
       "$HOME/Library/Caches/$ID" "$HOME/Library/HTTPStorages/$ID"

# 4. The app and the data.
to_trash "$APP" "Worklog.app"
if [ "${1:-}" != "--keep-data" ]; then to_trash "$DATA" "Worklog data"; fi

# 5. Report anything left.
LEFT=0
[ -e "$APP" ] && { echo "Still present: $APP"; LEFT=1; }
[ "${1:-}" != "--keep-data" ] && [ -e "$DATA" ] && { echo "Still present: $DATA"; LEFT=1; }
[ "$LEFT" = 0 ] && echo "Worklog is uninstalled. Empty the Trash to delete it for good."
