# Connecting an AI agent to Worklog (MCP)

Worklog includes a local [Model Context Protocol](https://modelcontextprotocol.io) server so an
agent such as Claude Code or Claude Desktop can read your time and write notes.

- It is a small program inside the app: `/Applications/Worklog.app/Contents/Helpers/WorklogMCP`.
- The agent starts it and talks to it over stdin/stdout. It opens no network port and sends nothing
  anywhere. (What the *agent* does with what it reads is up to the agent you connect.)
- It works whether or not the Worklog window is open.

## 1. Turn it on

Worklog → Settings → Notes → **AI agents (MCP)** → *Allow AI agents to connect*.

| Switch | Effect |
|---|---|
| Allow AI agents to connect | Off: every tool call is refused. |
| Read-only | Agents can read, but every write tool is refused. |
| Let agents see screenshots | Off by default. Screenshots can show private or other clients' information. |

## 2. Add it to your agent

**Claude Code** (the Settings screen has a button that copies this):

```bash
claude mcp add --scope user worklog -- "/Applications/Worklog.app/Contents/Helpers/WorklogMCP"
```

**Claude Desktop**: Settings → Developer → Edit Config, and add:

```json
{
  "mcpServers": {
    "worklog": {
      "command": "/Applications/Worklog.app/Contents/Helpers/WorklogMCP"
    }
  }
}
```

Restart the agent. To check the server by hand: `WorklogMCP --version`.

## 3. Tools

Read: `get_status`, `list_clients`, `list_projects`, `list_entries`, `get_entry`, `list_segments`,
`get_daily_summary`, `find_issues`, `suggest_note`, `export`, `get_screenshot`, `list_changes`,
`list_unassigned`, `list_payments`, `get_settings`.

Write: `set_customer_note`, `set_internal_note`, `update_entry`, `merge_entries`, `split_entry`,
`reassign_segments`, `create_manual_entry`, `set_current_project`, `start_tracking`, `stop_tracking`,
`pause_tracking`, `set_invoiced`, `record_payment`, `update_settings`, `create_project`,
`update_project`, `undo`.

Safeguards on every write tool:

- `dry_run: true` returns the before/after diff and saves nothing.
- Each saved change gets a `change_id`, is logged in `changes.jsonl` (time, tool, arguments,
  before, after, source `mcp`), and can be reverted with `undo`. Undo is refused if the same fields
  were changed again afterwards.
- Nothing is ever permanently deleted through MCP; there is no delete tool.
- Entries marked invoiced are read-only unless `override_invoiced: true` is passed.
- An agent can't widen its own access or what Worklog records. `update_settings` refuses to turn
  on agent access, writes or screenshot access, "Draft notes with Claude", window titles, browser
  pages or screenshots; to remove an excluded app; and to keep screenshots for less time. It can
  turn those down. `get_settings` says for each setting whether an agent may change it.
- Every tool carries MCP annotations: `readOnlyHint` for reads, `destructiveHint: false` only for
  writes that just add something (`create_manual_entry`, `record_payment`, `create_project`), and
  `idempotentHint` where repeating a call changes nothing more.
- Writes take the same file lock as the app and change only the fields involved, so nothing is
  lost if the app is open. The app picks the change up within a moment.

Notes on a few tools:

- Dates are local days, `YYYY-MM-DD`; `from`/`to` are inclusive and default to today.
- **Time zone.** A day runs midnight to midnight in the time zone this Mac is in *now*, for old days
  too. If the Mac has moved (say from New York to Israel), the same work is grouped into different
  days than before. To keep days in one fixed zone, pass `time_zone` (an IANA name such as
  `America/New_York`) to `list_entries`, `get_entry`, `list_segments`, `get_daily_summary`,
  `find_issues`, `suggest_note`, `export`, `list_changes`, `set_customer_note` and
  `set_internal_note`, and pass it on **every** call of the task. Replies say which zone they used
  (`time_zone`); `get_status` reports the Mac's own. Things to know:
  - The Worklog app itself always shows the Mac's own zone.
  - Notes are stored by entry id (`2026-12-04_default_b`), so both views share them: a note written
    for a date shows on that date in either zone, though the hours behind it can differ.
  - The tools that change sessions (`update_entry`, `merge_entries`, `split_entry`,
    `reassign_segments`, `create_manual_entry`) refuse `time_zone`: sessions are cut at midnight in
    the Mac's own zone. An edit made to a piece that starts at that midnight (a title, "not work",
    delete) is not applied in another zone's view.
- Entry fields: `date` (also given as `local_date`), `issues` (also given as `check_missing_note`,
  `check_under_15_min` and `check_tool_name_in_note`, the names the export uses), and
  `tool_names_in_note`.
- `get_entry` gives the entry's sessions and an `on_screen` summary; the raw rows (window title,
  URL, active or idle) come from `list_segments` with the same `entry_id`.
- `set_internal_note` replaces the private note. With `append: true` it adds the text as a new line
  instead, and does nothing if that line is already there.
- **Time with no project.** With two or more projects, Worklog asks which project it is after a
  break. Until the user answers, new time is held as "no project yet": it is in no entry and no
  total, so `list_entries` does not show it. `get_status` says `awaiting_job: true` while that is
  happening, and `list_unassigned` lists the held stretches with the project their window titles
  point to (`suggested_project_id`, from each project's keywords and repository folder name). Only
  the user gives held time a project, in the app. `set_current_project` switches the project new
  activity goes to.
  `list_projects` includes each project's `icon`, `repo_path`, `keywords` and `paid` (false for a
  personal project, which is tracked but never billed: its entries are non-billable).
- **Not working.** The user can say they are not working on any project. `get_status` then has
  `not_working: true` and `current_project: "Not working"`. That time is in no entry and no total,
  and only the user can move it to a project. An agent cannot choose it.
- `list_changes` reads the edit history (`changes.jsonl`), newest first. `source` is `app` for an
  edit made by hand in Worklog and `mcp` for one made by an agent. `get_entry` also returns
  `customer_note_last_change` (null if the note has not changed since logging began), so an agent
  can leave a note alone when the last change was made by hand.
- `suggest_note` returns evidence (window titles with minutes, commit messages, earlier notes) and
  a rough local draft. It saves nothing; the agent writes the note and calls `set_customer_note`.
- `split_entry` moves sessions into a second entry for the same day (`…_b_2`). Give `session_ids`,
  or a time `at` to cut there. `merge_entries` puts them back together.
- `reassign_segments` moves whole sessions. To move part of one, cut it first with `split_entry`.
- `start_tracking` / `stop_tracking` / `pause_tracking` use Worklog's pause. Worklog records only
  while the app is open; opening it, and macOS permissions, stay with the user.
- `export` types: `timesheet`, `sessions`, `everything`. The PDF summary is only in the app.
  Exports go to `~/Library/Application Support/Worklog/exports/` unless `output_dir` is given.

### Invoicing, payments, settings and projects

- `set_invoiced` does what Reports → Invoicing does: `invoiced: true` or `false` for `entry_ids`,
  or for a date range with optional `client`/`project_id`. Only billable time is marked invoiced
  (others come back in `skipped_not_billable`). Marking entries as not invoiced needs
  `override_invoiced: true`.
- `record_payment` is Record Income: `amount`, optional `date`, `project_id` or `client`, and `note`.
  It records the payment in Worklog only; no money moves. `list_payments` lists them with totals.
  Agents can't remove a payment; `undo` reverts one the agent recorded.
- `update_settings` takes the names `get_settings` shows (`default_rate`, `currency`,
  `rounding_minutes`, `ask_after_minutes`, `add_excluded_apps`, …). If any one is refused, nothing
  is changed. Pause and the current project keep their own tools.
- `create_project` and `update_project` cover name, client, rate (negative = use the default rate),
  personal (`paid: false`), colour, icon, keywords, repository folder and `archived`. Projects are
  archived, never deleted, and the last active project can't be archived. A new rate changes the
  amounts for all of that project's time, past included.

## 4. Example session

> **You:** List today's Worklog entries that have no customer note, suggest notes, show me first.

The agent calls:

```text
list_entries { "missing_note": true }
→ 1 entry: 2026-12-04_default_b, 3.4 h, issues: ["missing_note"]

suggest_note { "entry_id": "2026-12-04_default_b" }
→ evidence: window titles with minutes, commit messages, earlier notes

set_customer_note { "entry_id": "2026-12-04_default_b",
                    "note": "Built and tested the customer and event screens; fixed a calendar conflict when holding dates.",
                    "dry_run": true }
→ saved: false
  changes: [{ field: "notes.2026-12-04_default_b.customerNote", before: null, after: "Built and tested…" }]
```

> **You:** Looks good, apply it.

```text
set_customer_note { "entry_id": "2026-12-04_default_b", "note": "Built and tested…" }
→ saved: true, change_id: "chg-7fddeab3b3a4"

find_issues {}
→ count: 0
```

> **You:** Actually, undo that.

```text
undo { "change_id": "chg-7fddeab3b3a4" }
→ saved: true, reverted_tool: "set_customer_note"
```
