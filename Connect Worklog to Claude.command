#!/bin/bash
# Connect Worklog to Claude: one-time setup. Double-click this file to run it.
#
# What it does (it asks before changing anything, and backs up each file first):
#   1. Adds the "worklog" server to the Claude desktop app's config
#      (~/Library/Application Support/Claude/claude_desktop_config.json). Everything else in
#      that file is kept.
#   2. Turns on Worklog's "Allow AI agents to connect" switch (Settings → Notes),
#      with Read-only off, so Claude can write customer notes.
#   3. If the Claude Code command-line tool is installed, adds the server there too.
# It deletes nothing and sends nothing anywhere.
set -u

MCP="${WORKLOG_MCP:-/Applications/Worklog.app/Contents/Helpers/WorklogMCP}"
CLAUDE_DIR="$HOME/Library/Application Support/Claude"
CLAUDE_CFG="$CLAUDE_DIR/claude_desktop_config.json"
WL_DIR="$HOME/Library/Application Support/Worklog"
STAMP="$(date +%Y-%m-%d_%H%M%S)"
PY="$(command -v python3 || echo /usr/bin/python3)"

finish() { echo; read -r -p "Press Return to close. " _; exit "${1:-0}"; }

echo "Connect Worklog to Claude"
echo "========================="
echo

if [ ! -x "$MCP" ]; then
    echo "STOPPED: the installed Worklog doesn't have the agent helper yet:"
    echo "  $MCP"
    echo "Install Worklog in the Applications folder first."
    echo "Then double-click this file again. Nothing was changed."
    finish 1
fi
if ! "$PY" -c 'import json' >/dev/null 2>&1; then
    echo "STOPPED: python3 was not found. Nothing was changed."
    finish 1
fi
if [ ! -d "$CLAUDE_DIR" ]; then
    echo "STOPPED: the Claude desktop app's folder was not found:"
    echo "  $CLAUDE_DIR"
    echo "Open the Claude app once, then run this again. Nothing was changed."
    finish 1
fi
if [ ! -f "$WL_DIR/settings.json" ]; then
    echo "STOPPED: Worklog's settings were not found. Open Worklog once, then run this again."
    echo "Nothing was changed."
    finish 1
fi

echo "This will:"
echo "  1. add the worklog server to Claude's config (a backup is kept beside it)"
echo "  2. turn on \"Allow AI agents to connect\" in Worklog (a backup is kept in Worklog's backups folder)"
echo
read -r -p "Press Return to continue, or close this window to cancel. " _
echo

# 1. Claude desktop app config -------------------------------------------------------------
"$PY" - "$CLAUDE_CFG" "$MCP" "$STAMP" <<'PYEOF'
import json, os, shutil, sys
path, cmd, stamp = sys.argv[1], sys.argv[2], sys.argv[3]
data = {}
exists = os.path.exists(path) and os.path.getsize(path) > 0
if exists:
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
    except Exception as e:
        print("1. STOPPED: Claude's config file is not valid JSON, so it was left alone (%s)." % e)
        sys.exit(2)
    if not isinstance(data, dict) or not isinstance(data.get("mcpServers", {}), dict):
        print("1. STOPPED: Claude's config file has an unexpected shape, so it was left alone.")
        sys.exit(2)
servers = data.setdefault("mcpServers", {})
current = servers.get("worklog")
if isinstance(current, dict) and current.get("command") == cmd:
    print("1. Claude's config already has the worklog server. No change.")
    sys.exit(0)
if exists:
    backup = "%s.backup-%s" % (path, stamp)
    shutil.copy2(path, backup)
    print("   Backup: %s" % backup)
if isinstance(current, dict):
    current["command"] = cmd
else:
    servers["worklog"] = {"command": cmd}
tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
    f.write("\n")
os.replace(tmp, path)
print("1. Added the worklog server to Claude's config.")
PYEOF
STEP1=$?

# 2. Worklog: allow agents ---------------------------------------------------------------------
"$PY" - "$WL_DIR" "$STAMP" <<'PYEOF'
import fcntl, json, os, shutil, sys
root, stamp = sys.argv[1], sys.argv[2]
path = os.path.join(root, "settings.json")
lock = os.open(os.path.join(root, ".lock"), os.O_CREAT | os.O_RDWR, 0o644)
fcntl.flock(lock, fcntl.LOCK_EX)          # the same lock Worklog itself takes
try:
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
    except Exception as e:
        print("2. STOPPED: Worklog's settings could not be read, so they were left alone (%s)." % e)
        sys.exit(2)
    if not isinstance(data, dict):
        print("2. STOPPED: Worklog's settings have an unexpected shape, so they were left alone.")
        sys.exit(2)
    if data.get("mcpEnabled") is True and data.get("mcpReadOnly", False) is False:
        print("2. Worklog already allows AI agents to connect. No change.")
        sys.exit(0)
    backups = os.path.join(root, "backups")
    os.makedirs(backups, exist_ok=True)
    backup = os.path.join(backups, "settings-before-claude-connect-%s.json" % stamp)
    shutil.copy2(path, backup)
    print("   Backup: %s" % backup)
    data["mcpEnabled"] = True
    data["mcpReadOnly"] = False
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, sort_keys=True, ensure_ascii=False)
        f.write("\n")
    os.replace(tmp, path)
    print("2. Turned on \"Allow AI agents to connect\" in Worklog (Read-only off; screenshots setting untouched).")
finally:
    fcntl.flock(lock, fcntl.LOCK_UN)
    os.close(lock)
PYEOF
STEP2=$?

# 3. Claude Code command-line tool (optional) ------------------------------------------------
CLAUDE_CLI=""
for c in "$(command -v claude 2>/dev/null)" "$HOME/.local/bin/claude" "$HOME/.claude/local/claude" /opt/homebrew/bin/claude /usr/local/bin/claude; do
    if [ -n "$c" ] && [ -x "$c" ]; then CLAUDE_CLI="$c"; break; fi
done
if [ -n "$CLAUDE_CLI" ]; then
    if "$CLAUDE_CLI" mcp get worklog >/dev/null 2>&1; then
        echo "3. Claude Code already has the worklog server. No change."
    elif "$CLAUDE_CLI" mcp add --scope user worklog -- "$MCP" >/dev/null 2>&1; then
        echo "3. Added the worklog server to Claude Code."
    else
        echo "3. Could not add it to Claude Code (not needed for the scheduled task). To do it by hand:"
        echo "   claude mcp add --scope user worklog -- \"$MCP\""
    fi
else
    echo "3. Claude Code command-line tool not found. Skipped (not needed for the scheduled task)."
fi

echo
echo "Check: $("$MCP" --version 2>&1 | head -1)"
echo

if [ "$STEP1" -ne 0 ] || [ "$STEP2" -ne 0 ]; then
    echo "Not finished: see the STOPPED line above."
    finish 1
fi

echo "Done. Claude has to be restarted to see Worklog."
read -r -p "Restart the Claude app now? Type y and press Return (anything else = I'll do it later): " ANSWER
if [ "$ANSWER" = "y" ] || [ "$ANSWER" = "Y" ]; then
    osascript -e 'tell application "Claude" to quit' >/dev/null 2>&1
    sleep 3
    open -a "Claude" && echo "Claude is reopening."
else
    echo "OK. Quit Claude (Cmd+Q) and open it again when you're ready."
fi
finish 0
