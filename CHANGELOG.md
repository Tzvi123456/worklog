# Changes

## 2.3.1

- Labels such as "Invoiced" no longer get squeezed into a tall, unreadable pill next to a long
  title in the Timeline. The title is shortened instead.

## 2.3.0

- **Reports fit the window.** With custom dates there wasn't room for all the controls, so the page
  was cut off on both sides. When the window is narrow, the controls now move onto two rows.
- **Agents can do your bookkeeping.** A connected AI agent can now mark work as invoiced or not
  invoiced, record payments you received, read and change settings, and add, rename, re-rate and
  archive projects. These are the same things you can do in Reports and Settings, with the same
  safeguards as other agent changes: each can be previewed first, is logged, and can be undone.
- **What only you can change.** An agent can't turn on its own access, writing or screenshots,
  turn on drafting notes with Claude, or make Worklog record more (window titles, browser pages,
  screenshots, fewer excluded apps, or deleting screenshots sooner). It can only turn those down.

## 2.2.5

- **Quitting asks first.** Worklog records only while it is open, and macOS reopens it only when
  you log in, not when the Mac wakes. So ⌘Q and the menu bar's Quit button now ask before
  quitting, and offer to pause instead. Logging out, restarting and updates are not affected.

## 2.2.4

- The Resume button in the menu bar no longer looks washed out in dark mode.

## 2.2.3

- **A new app icon**, layered in the Liquid Glass style on macOS 26 and later.
- If macOS shows Worklog as allowed in Privacy & Security but the banner at the top still asks
  for access, the banner now explains the fix: remove Worklog from the list with the minus (−)
  button and press Grant Access again.

## 2.2.2

- **Better note suggestions.** On a Mac with Apple Intelligence, Suggest now writes the draft with
  Apple's own model, which runs on your Mac: nothing is sent anywhere. You can turn it off in
  Settings → Notes. Elsewhere Suggest works as before.
- **Notes** lists the newest day first.
- When a permission is missing, the banner at the top now says what to do and opens the right
  page of System Settings.

## 2.2.1

- A new app icon.

## 2.2.0

- **Updates.** Worklog can update itself: "Check for Updates…" in Settings → General and in the
  app menu, and an optional automatic check. An update is installed only if it is signed with
  Worklog's key.
- Before a new build replaces the installed app, the build now proves that it starts.

## 2.1.0

- **Not Working** is always a choice, in the project pop-up and in the question after a break, for
  time that isn't for any project. While it is chosen only "active, in this app" is recorded, the
  time is counted nowhere, and coming back after a break always asks what you are doing.
- **Personal projects**: turn off "Paid work" on a project to track it without ever billing it.
- "Ask even when there is only one project", for a Mac that is also used for other things.
- **Reports** has an All time range.
- **Notes** is laid out as what the entry was (left) and what to say about it (right), with a
  summary of the period and a filter for what still needs fixing.
- **Settings** is split into five pages: General, Projects, Billing, Notes, Privacy.
- The Calendar page is gone.
- A new app icon.

## 2.0.0

Worklog is now one app. It records by itself while it is open, instead of through a separate
background helper.

- **Recording** happens inside the app, once a minute, off the main thread. Quitting Worklog stops
  recording; closing its window does not. Settings → General → "Open Worklog at login" keeps it
  going across restarts, and the welcome screens offer it.
- **Permissions** now belong to Worklog itself (one entry in System Settings, named Worklog). They
  are requested only when you press Grant.
- **Opened at login**, Worklog stays in the menu bar without putting its window in front of you.
- **Releases**: `./build.sh release` makes a Developer ID signed, notarized installer. The version
  and the app identifier live in one file.
- Removed everything specific to the first user's setup: the built-in project name, the one-time
  backup from an earlier upgrade, and the shared repository folder setting.

Upgrading from 1.x: install as usual. The old background helper is switched off for you. Then, once:
grant Accessibility (and Screen Recording or Automation, if you use them) to **Worklog** in
Settings → Privacy, because the grants made to "Worklog Sampler" no longer apply.

## 1.3

- Several projects, each with an icon or photo, client, rate, repository folder and keywords.
- After a break Worklog asks which project the new time is for; until answered the time is held
  with no project and counted nowhere. Suggestions come from keywords and the repository folder.
- The question appears the moment you are back, without polling, and never at the lock screen.
- A project looks the same everywhere: a round mark, then its name.

## 1.0 – 1.2

- Automatic sessions from one sample a minute; Timeline, Calendar, Reports.
- Timesheet entries with customer and internal notes, checks and exports.
- A local MCP server so an AI agent can read entries and write notes, with undo.
