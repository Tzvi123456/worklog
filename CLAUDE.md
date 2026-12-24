# Worklog: notes for Claude

Worklog is a macOS (14+) menu bar app that records what the user is doing once a minute and turns
it into sessions, timesheet entries and notes they bill from. README.md describes the product,
CHANGELOG.md its history, docs/MCP.md the agent tools. Read those before changing behaviour.

## What matters most

1. **The installed app is in daily use for billing.** A broken `/Applications/Worklog.app` means
   lost hours. Never install a build that hasn't passed the tests, and always install through
   `./build.sh install`, which also proves the new app starts before it replaces the old one.
2. **Recorded data is never modified or deleted.** It lives in `~/Library/Application Support/Worklog/`.
   Raw logs (`logs/*.jsonl`) are append-only; edits are overlays in `entries.json` and
   `timesheet.json`. Tests and experiments use `WORKLOG_DIR=/some/temp/folder`, never the real folder.
3. **This repository is public.** No names, client names, real window titles, paths under a real
   home folder, keys or passwords in code, tests, docs or commit messages. Exports and reports in
   this folder are ignored by git on purpose; never add them.
4. **Ask before anything leaves this Mac**: pushing, publishing a release, changing the repository's
   settings. Show what will be published first.

## Commands

```bash
./build.sh test       # unit tests (Swift Testing); run before every install and release
./build.sh            # build and sign dist/build.noindex/Worklog.app (hidden from Spotlight)
./build.sh install    # build, verify it starts, replace /Applications/Worklog.app, reopen it
./build.sh release    # Developer ID signed + notarized dmg and appcast.xml in dist/release/
```

After `./build.sh install`, the Claude desktop app must be quit and reopened before it picks up the
new agent helper (`Worklog.app/Contents/Helpers/WorklogMCP --version` shows what is installed).

The two `*.command` files are one-time setup helpers that other people building Worklog need
(connecting Claude, setting up update signing); the owner no longer runs scripts by hand.

The app icon's source is `Resources/AppIcon.icon`, a layered Liquid Glass icon made in Icon Composer.
After changing it, run `./build.sh icon` (needs Xcode's actool) to remake `Resources/Assets.car`
(macOS 26+) and `Resources/AppIcon.icns` (macOS 14–15); both are committed so builds don't need Xcode.

## Releasing

1. Raise `version` in `Sources/WorklogCore/Version.swift`. The updater compares versions, so it
   must be higher than the last release.
2. Add a `## <version>` section at the top of CHANGELOG.md, in plain language (it becomes the
   release notes that users read).
3. `./build.sh test`, then `./build.sh install` and let the owner try it, unless they say to skip.
4. Commit and push, then `./build.sh release`.
5. With the owner's go-ahead, publish both files in `dist/release/` as release `v<version>`:
   `gh release create "v<version>" dist/release/Worklog-<version>.dmg dist/release/appcast.xml --title "Worklog <version>" --notes "<the changelog section>"`
   The tag must be exactly `v<version>`: the download address inside appcast.xml uses it.

Signing uses the "Developer ID Application" certificate and the `worklog-notary` keychain profile;
the update key is in the keychain too. If macOS asks to use the keychain, the owner answers.
Installed copies read `releases/latest/download/appcast.xml` from this repository.

Do not change `bundleID` in Version.swift: macOS ties permissions and preferences to it.

## How it is built

- `Sources/WorklogCore`: no UI. Models, storage, session rules, timesheet, export, agent tools.
  Everything here is covered by tests in `Tests/WorklogCoreTests`. Put logic here when it can be
  written without AppKit, and test it.
- `Sources/Worklog`: the app. `Recorder` (one sample a minute, on its own queue, never the main
  thread), `ReturnWatcher` + `AppModel.checkForReturn` (asks "which project?" the moment the user is
  back, without polling), `Permissions`, `Updates` (Sparkle), views.
- `Sources/WorklogMCP`: a thin stdio adapter over `WorklogCore.AgentAPI`.
- SwiftPM, Swift 5 language mode. `AppModel` is `@MainActor @Observable`. `build.sh` assembles and
  signs the bundle by hand (there is no Xcode project): Sparkle's helpers are signed first, then
  the framework, the agent helper, then the app.
- Without full Xcode the build uses the macOS 26 SDK from the Command Line Tools (see build.sh).

Rules that are easy to break:

- **Adding a stored field to a model** (`Project`, `WorklogSettings`, `Sample`, …): add it to the
  custom `init(from:)` with a default, and to `ExportSchema` in FullExport.swift. The test
  `everyModelFieldIsInTheSchema` fails otherwise.
- **Settings are written field by field** (`Store.commit`), because the app and the agent helper
  both write them. Never save a whole stale copy over the file.
- **Agent tool names and JSON field names are a contract.** Scheduled agents depend on them
  (`check_under_15_min`, `awaiting_job`, `not_working`, `time_zone`, `list_unassigned`, …). Add, don't rename.
- **The break rule** (`JobGate` in ProjectMatcher.swift) is shared by the instant check and the
  recorder. A break runs from the later of the last recorded input and `projectChosenAt`. Past bugs
  here asked the question repeatedly; the tests `comingBackIsNoticedAtOnce` and
  `comingBackFromNotWorkingAlwaysAsks` pin the behaviour.
- **Reserved project ids**: `unassigned` (no project yet; held, counted nowhere) and `off`
  (not working; only the app is recorded, counted nowhere). Neither is ever in `settings.projects`.

## Product rules

- **Privacy.** No network calls except the update check (after the user agrees) and "Draft notes
  with Claude" (off by default, shows the text first). Apple Intelligence drafting (`OnDeviceDrafter`)
  is on-device only; FoundationModels is weakly linked so the app still opens on macOS 14. No permission prompt unless the user presses
  Grant. While "Not Working", no window titles, addresses or screenshots are stored.
- **Light on the Mac.** No polling loops. React to system notices, one-shot timers and the
  once-a-minute sample. Anything that waits on another app runs off the main thread.
- **Never decide for the user.** Projects are suggested, never switched or assigned automatically.
- **One way to show a project**: its round mark, then its name (`ProjectBadge`, `ProjectTag`,
  `ProjectMenuLabel` in Support.swift). The word in the interface is "project", never "job"
  (some identifiers still say job).
- **Interface text** is plain English a non-programmer understands. Explanations go in section
  footers. Reuse `Card`, `Badge` and the grouped `Form` style rather than inventing new chrome.

## State of things

- 2.0 moved recording into the app, 2.1 added Not Working, personal projects and the redesigned
  Notes and Settings, 2.2 added self-update. All of it was written without a compiler at hand and
  verified only by the unit tests and the owner's use, so look at the interface with fresh eyes.
- Updating from one release to the next has not been exercised yet: it needs a second release.
- Ideas raised but not done: a configurable short-entry minimum (today fixed at 15 minutes), building releases on
  GitHub instead of this Mac.
