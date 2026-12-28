# Worklog

An automatic time tracker for macOS 14 and later. It records when you are active, in which app
and (if you allow it) on what, groups that into sessions per project, and turns them into
timesheet entries with notes you can bill from.

Everything stays on your Mac, in `~/Library/Application Support/Worklog/`. Worklog goes online
for two things only, and neither sends anything about you or your work:

- **Updates.** If you agree when it asks, it checks the download site for a newer version.
- **"Draft notes with Claude"** (Settings → Notes), off by default: it sends the text it shows you
  to api.anthropic.com when you press Send.

## Installing

1. Download `Worklog-<version>.dmg` from this repository's Releases page, open it and drag Worklog
   to Applications.
2. Open Worklog. The welcome screens offer to open it at login and to turn on the optional details.

Worklog records while it is open. Closing its window leaves it running in the menu bar (the clock
icon); quitting it stops recording until you open it again, which is why it offers to open at login.
macOS opens login items only when you log in, not when the Mac wakes from sleep, so Quit (⌘Q or the
menu bar's Quit button) asks first and offers to pause instead.

### Permissions (all optional)

Without any permission Worklog still records when you were active and in which app.

| Permission | What it adds | Where |
|---|---|---|
| Accessibility | Window titles, so sessions are named by what was open | Settings → Privacy |
| Screen Recording | A screenshot every few minutes, kept on this Mac | Settings → Privacy (takes effect after reopening Worklog) |
| Automation | The front tab's title and address in Safari and Chrome | Settings → Privacy, while the browser is open |

Worklog never asks for these by itself; each is requested when you press Grant.

### What it records, and when

One sample a minute: seconds since your last keyboard or mouse input, the frontmost app, and the
details you turned on. Nothing is recorded while the screen is locked, while another user is at
the Mac, or while recording is paused. Raw samples are never changed afterwards: renaming, moving
time between projects and notes are stored separately on top of them.

## Customer notes (Notes tab)

A **timesheet entry** is one project's work for one day (billable and non-billable kept apart).
It is what you copy into the client's timesheet. Each entry has:

- a **customer note**: what the client sees. Plain English, past tense, about the work done;
- an **internal note**: yours only, never in the Timesheet export.

The Notes tab shows a day or a week with one row per entry. Type, press Tab to move on; notes save
by themselves. Orange badges mark the three checks: no customer note, under 15 minutes, and an app
or tool name in the note (allow a word in Settings → Notes if it is flagged wrongly).

**Suggest** drafts a note from the entry's window titles, commit messages (from the project's
repository folder, Settings → Projects) and your earlier notes, with app names removed. It is only
a draft until you press Use. There are three ways it can write the draft:

- **Apple Intelligence** (on by default where available: macOS 26 or later on Apple silicon, with
  Apple Intelligence turned on). Apple's model runs on this Mac, so nothing is sent anywhere. It
  writes a readable sentence but can get details wrong, so read it before using it.
- **A rough draft** made from the main window titles or commit messages, when Apple Intelligence
  is off or unavailable, or when its answer can't be used.
- **Claude**, if you turn on "Draft notes with Claude" and add an Anthropic API key. Suggest first
  shows the exact text, and sends it only when you press Send.

An entry's duration is the sum of its sessions, so it is less than End minus Start when you took
breaks. An agent can split an entry into two or merge them back (see docs/MCP.md).

## Projects

Settings → Projects lists your projects; click one to edit it. Each has a name and client, an icon,
an hourly rate, and a repository folder and keywords that Worklog recognises it by.

A project is always shown the same way: a round mark, then its name. The mark is the project's
photo if it has one, otherwise its emoji or the first letter of its name on the project's color.
The same mark appears in the header, the menu bar, every menu and pop-up, the Timeline, Notes
and Reports.

With two or more projects:

- The header and the menu bar panel get a pop-up for the current project, and the menu bar shows
  its mark next to the clock.
- **Which project?** After a break (30 minutes by default, Settings → Projects), Worklog
  stops filing new time under the old project and asks which one it is. Until you answer, the time
  is held as "No project yet": it shows in the Timeline with a "Needs a project" badge but is in no
  total and no timesheet entry. Answering gives the held time to that project. The question appears a moment after you are back: Worklog is told
  when the Mac is unlocked, and while you are away (or after the Mac wakes) it waits for the first
  mouse movement or key press. It never asks at the lock screen, and it does not poll.
- **Suggestions.** A project's keywords and its repository folder name are looked for in window
  titles, page addresses and app names. The best match is suggested in the question, on held time
  (the bar under the header), and, when you are recording under one project but the screen points
  to another, as an offer to switch. Worklog never assigns or switches by itself.
- A project's repository folder also supplies the commit messages for its note drafts.

### Not working, and personal projects

**Not Working** is always one of the choices, in the project pop-up and in the question. Use it for
time that isn't for any project, on a Mac you also use for other things. While it is chosen,
Worklog records only that you were active and in which app: no window titles, no addresses, no
screenshots. That time is counted nowhere, but if it turns out to have been work you can move it to
a project in the Timeline. When you come back after a break, Worklog always asks what you are doing,
so work is never left out because nobody switched back.

A **personal project** (turn off "Paid work" in the project's settings) is tracked like any other
and shows in Reports, so you can see how long it took, but it is never billed.

With one project Worklog normally has nothing to ask. Turn on "Ask even when there is only one
project" (Settings → Projects) to be asked after every break anyway.

Reports has an **All time** range, for how long a project has taken in total.

## Exports

| Export | Where | What |
|---|---|---|
| Timesheet CSV | Notes → Export Timesheet…, or Reports → Export | One row per timesheet entry: Date, Client, Project, Start, End, Duration, Hours, Billable, Invoiced, Customer note, Issues |
| CSV | Reports → Export → CSV… | One row per session |
| PDF Summary | Reports → Export → PDF Summary… | Daily totals, rate, amount due |
| Export Everything | Reports → Export → Export Everything… | A folder (or .zip) of linked CSV files with `README.md`, `schema.json` and `settings.json` |

Export Everything options: date range, project, copy screenshot files (default: paths only),
redact window titles and URLs, one combined `all.csv`, zip. It streams to disk day by day off the
main thread, with progress and cancel. The export's own README explains every file; `schema.json`
lists every column. `Tests/…/FeatureTests.swift` fails if a model gains a field that is not in the
schema.

## Data files

```
logs/YYYY-MM-DD.jsonl   raw samples, one line a minute, never modified
entries.json            your edits to sessions, manual entries, splits, payments
timesheet.json          customer and internal notes, and split-off entries
settings.json           settings and projects
changes.jsonl           history of edits made in the app and by agents (used for undo)
screenshots/            HEIC files by day
project-images/         pictures chosen for projects
```

The app and the agent helper share a file lock and write only the fields they changed, so they can
both be open without overwriting each other.

Days run midnight to midnight in the time zone the Mac is in now, including for past days, so
moving the Mac to another zone regroups old work into different days. The app always shows it that
way; agents can ask for a fixed zone instead (`time_zone`, see [docs/MCP.md](docs/MCP.md)).

## AI agents

Worklog includes a local MCP server, so an agent such as Claude can read your entries, write
notes, mark work invoiced, record payments and change settings (never its own access). It is off until you turn it on (Settings → Notes), runs only when the agent starts it,
and opens no network port. See [docs/MCP.md](docs/MCP.md).

## Building from source

Needs the Swift toolchain (Xcode, or the Command Line Tools).

```bash
./build.sh            # builds and signs dist/build.noindex/Worklog.app
./build.sh install    # …and copies it to /Applications/Worklog.app
./build.sh test       # unit tests
./build.sh dmg        # dist/Worklog-<version>.dmg, a drag-to-Applications installer
./build.sh release    # the same, signed with a Developer ID and notarized, plus appcast.xml for the updater
./uninstall.sh        # remove the app, its login item, permissions, preferences and data (to the Trash)
```

`./build.sh install` replaces the installed app only if the build succeeds and the new app starts;
run `./build.sh test` first.

`build.sh` signs with the "Developer ID Application" certificate if one is in the keychain, else an
"Apple Development" one (or `SIGN_IDENTITY=…`), otherwise ad-hoc. Using the same certificate as
releases keeps macOS's permission grants when the app updates itself. With ad-hoc signing macOS forgets the permission grants on
every rebuild.

Without a full Xcode the script builds against the macOS 26 SDK: the Command Line Tools' macOS 27
SDK needs a SwiftUI macro plugin that only ships with Xcode.

`build.sh` also stamps the app as built for the running macOS version (SwiftPM would otherwise
record the macOS 14 deployment target as the SDK, and macOS then draws the old window chrome).
Override with `APPEARANCE_SDK=26.0 ./build.sh` if a future macOS misbehaves.

## Updates

Worklog updates itself with [Sparkle](https://sparkle-project.org). Settings → General has
"Check for Updates…" and a switch for checking automatically; the app menu has the same command.
An installed copy reads `appcast.xml` from this repository's newest release and installs a download
only if it is signed with the key built into the app.

## Releasing

A build that other people can open without a warning must be signed with a Developer ID
certificate and notarized by Apple. Both need a paid Apple Developer Program membership.

One-time setup on the Mac that makes releases:

1. The repository that releases are published in has to be public, or installed copies can't
   reach them. That is normally this repository.
2. Create a **Developer ID Application** certificate (developer.apple.com → Certificates, or
   Xcode → Settings → Accounts → Manage Certificates → +) so it is in your keychain.
3. Create an app-specific password at account.apple.com (Sign-In and Security → App-Specific
   Passwords), then save your notarization sign-in in the keychain under the name `worklog-notary`:

   ```bash
   xcrun notarytool store-credentials worklog-notary --apple-id you@example.com --team-id YOURTEAMID
   ```

   It asks for the app-specific password and stores it in the keychain; nothing is written to this folder.
4. Double-click `Set Up Updates.command`. It makes the key releases are signed with (the private
   half stays in your keychain; back it up as the script shows) and writes the public half and the
   repository's name into `Sources/WorklogCore/Version.swift`.

For each release:

1. Raise the version in `Sources/WorklogCore/Version.swift` and describe the release under a
   `## <version>` heading in `CHANGELOG.md` (that text becomes the release notes).
2. Run `./build.sh test`, then `./build.sh release`. It builds, signs, has Apple notarize the app
   and the dmg, signs the dmg for the updater and writes both files to `dist/release/`.
3. Publish both files as release `v<version>` (the tag must be exactly that, because the download
   address in `appcast.xml` uses it):
   `gh release create "v<version>" dist/release/Worklog-<version>.dmg dist/release/appcast.xml`

Installed copies then offer the new version. The updater compares version numbers, so a release
must always have a higher version than the one before.

The app's identifier (`bundleID` in `Version.swift`) should be settled before the first public
release: macOS ties permissions and preferences to it, so changing it later makes everyone grant
permissions again.

## Layout

```
Sources/WorklogCore      Sample/Settings/Entries, LogReader/LogWriter, SessionBuilder, SessionOverlay, ProjectResolver,
                         Timesheet (entries, notes, checks), Store (lock, diff, change log), FullExport, AgentAPI, NoteSuggester,
                         ProjectMatcher (project suggestions from keywords, and the "ask after a break" rule), Version
Sources/Worklog          the app: Recorder (one sample a minute), Screenshot, Permissions, ReturnWatcher (notices you are back), Updates,
                         AppModel, LogStore (off-main parsing + per-day cache), views, Report/Export
Sources/WorklogMCP       main.swift: MCP stdio server, a thin adapter over AgentAPI (official MCP Swift SDK)
Resources                Info.plist, the entitlements, AppIcon.icon (the layered icon, an Icon Composer file)
                         and Assets.car + AppIcon.icns made from it (`./build.sh icon`, needs Xcode)
Tests/WorklogCoreTests   session rules, overlays, log format, notes, export schema and links, agent tools, the break rule
```

`WORKLOG_DIR=/some/folder` redirects the data folder for the app and the agent helper (handy for
testing). An app started this way only looks: it records nothing and asks nothing.

The first build downloads the MCP Swift SDK and Sparkle (see `Package.swift`), so it needs a network
connection once.

Auto-assignment rules for projects can be added as another `ProjectResolver` conformance
(`Sources/WorklogCore/Sessions.swift`) without touching the sample format or session logic.

## License

MIT. See [LICENSE](LICENSE). Worklog includes [Sparkle](https://sparkle-project.org) and the
[MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk), each under its own license.
