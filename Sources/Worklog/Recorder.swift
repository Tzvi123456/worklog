import AppKit
import ApplicationServices
import WorklogCore

/// Records what the user is doing: one sample a minute while Worklog is open.
///
/// A sample is how long ago the last keyboard or mouse input was, the frontmost app and, where the
/// user allowed it, the window title, the browser tab and a screenshot. It becomes one line in the
/// day's log. Nothing is recorded while the screen is locked, while another user is at the Mac, or
/// while recording is paused. While the user is "not working", only the idle time and the app are.
///
/// Everything that can wait on another process (the window server, the frontmost app, a browser)
/// runs on the recorder's own queue, never on the main thread, so a slow or stuck app can't freeze
/// Worklog's windows. The recorder never shows a permission prompt: it uses what has been granted.
enum Recorder {
    private static let queue = DispatchQueue(label: "worklog.recorder", qos: .utility)
    @MainActor private static var loop: Task<Void, Never>?
    @MainActor private static var activity: NSObjectProtocol?
    // Only read and written on `queue`.
    private static var lastScreenshot: Date?
    private static var lastPruneDay: String?

    /// Starts recording. Does nothing if it is already running.
    @MainActor static func start() {
        guard loop == nil else { return }
        // macOS slows the timers of apps that have no window on screen ("App Nap"), which would
        // leave holes in the record. This tells it Worklog is doing something the user asked for.
        // It does not keep the Mac or its display awake.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "Recording activity once a minute")
        loop = Task.detached(priority: .utility) {
            var next = ContinuousClock.now
            while !Task.isCancelled {
                await sample()
                // Once a minute. After the Mac has slept, the next sample comes shortly after it wakes.
                next = max(next + .seconds(60), ContinuousClock.now + .seconds(10))
                try? await Task.sleep(until: next, tolerance: .seconds(3), clock: .continuous)
            }
        }
    }

    /// What one look at the screen found, before the screenshot.
    private struct Reading: Sendable {
        var tz: Int
        var day: String
        var idle: Int
        var bundleID: String?
        var appName: String?
        var title: String?
        var url: String?
        var wantsScreenshot: Bool
    }

    private static func sample() async {
        let now = Date()
        guard let reading = await onQueue({ read(at: now) }) else { return }
        var name: String?
        if reading.wantsScreenshot {
            let file = Timestamp.hhmm(now, tz: reading.tz) + ".heic"
            let folder = Paths.screenshotDir(day: reading.day)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if await Screenshot.capture(to: folder.appendingPathComponent(file)) { name = file }
        }
        let shot = name
        await onQueue { write(reading, shot: shot, at: now) }
    }

    private static func onQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    /// Looks at the screen. Returns nil when there is nothing to record now: this user isn't at an
    /// unlocked screen, or recording is paused.
    private static func read(at now: Date) -> Reading? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              (session["kCGSSessionOnConsoleKey"] as? Bool) == true,
              (session["CGSSessionScreenIsLocked"] as? Bool) != true else { return nil }
        let settings = WorklogSettings.load()
        if settings.isPaused(at: now) { return nil }
        Paths.ensureDirectories()

        // A long-running app keeps the time zone it started with unless told to look again.
        NSTimeZone.resetSystemTimeZone()
        let tz = TimeZone.current.secondsFromGMT(for: now)
        let idle = max(0, Int(CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)))
        let front = NSWorkspace.shared.frontmostApplication
        let bundleID = front?.bundleIdentifier

        // While the user is not working, only "active, in this app" is recorded: no window titles,
        // no addresses, no screenshots.
        let working = settings.currentProjectID != Project.offID

        var title: String?
        if working, settings.captureWindowTitles, let pid = front?.processIdentifier { title = windowTitle(pid: pid) }

        var url: String?
        if working, settings.captureBrowserTabs, let bundleID, bundleID == "com.apple.Safari" || bundleID == "com.google.Chrome" {
            let tab = browserTab(bundleID: bundleID)
            if let tabTitle = tab.title { title = tabTitle }
            url = tab.url
        }

        let excluded = bundleID.map { settings.excludedApps.contains($0) } ?? false
        let due = now.timeIntervalSince(lastScreenshot ?? .distantPast) >= Double(settings.screenshotIntervalMinutes) * 60 - 5
        let wantsScreenshot = working && settings.screenshotsEnabled && idle < 60 && due && !excluded && CGPreflightScreenCaptureAccess()

        return Reading(tz: tz, day: Timestamp.day(now, tz: tz), idle: idle, bundleID: bundleID, appName: front?.localizedName,
                       title: title, url: url, wantsScreenshot: wantsScreenshot)
    }

    /// The focused window's title, if Worklog has Accessibility access. Waits at most a quarter of
    /// a second for the app to answer.
    private static func windowTitle(pid: pid_t) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &value) == .success,
              let text = value as? String, !text.isEmpty else { return nil }
        return String(text.prefix(300))
    }

    /// The front tab's title and address in Safari or Chrome, if Worklog is allowed to ask them.
    private static func browserTab(bundleID: String) -> (title: String?, url: String?) {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false) == noErr else { return (nil, nil) }
        let ask = bundleID == "com.apple.Safari"
            ? "tell application id \"com.apple.Safari\" to if (count of windows) > 0 then return {name, URL} of current tab of front window"
            : "tell application id \"com.google.Chrome\" to if (count of windows) > 0 then return {title, URL} of active tab of front window"
        // A busy browser must not hold the recorder up: give up after a few seconds.
        let source = "with timeout of 5 seconds\n" + ask + "\nend timeout"
        var error: NSDictionary?
        guard let result = NSAppleScript(source: source)?.executeAndReturnError(&error), result.numberOfItems == 2 else { return (nil, nil) }
        var title: String?
        var url: String?
        if let text = result.atIndex(1)?.stringValue, !text.isEmpty { title = String(text.prefix(300)) }
        if let text = result.atIndex(2)?.stringValue, !text.isEmpty { url = String(text.prefix(500)) }
        return (title, url)
    }

    /// Appends the sample to the day's log, stamped with the current project.
    private static func write(_ reading: Reading, shot: String?, at now: Date) {
        if shot != nil { lastScreenshot = now }

        // Back after a break, with two or more projects to choose from: stop stamping the old
        // project. New time is held with no project until the user says which one it is. The app
        // usually asks the moment the user is back (see ReturnWatcher); this is the same rule,
        // applied once a minute, for when it couldn't tell.
        let settings = WorklogSettings.load()
        var project = settings.currentProjectID
        if JobGate.shouldAsk(settings: settings, lastActivity: JobGate.lastActivity(before: now, tz: reading.tz),
                             hasHistory: JobGate.hasHistory(), now: now, idle: reading.idle) {
            var waiting = settings
            waiting.lastJobID = settings.currentProjectID
            waiting.currentProjectID = Project.unassignedID
            // Locked, field-level write: anything saved meanwhile by the app or an agent is kept.
            _ = Store.commit(.settings, old: WorklogState(settings: settings), new: WorklogState(settings: waiting), log: false)
            project = Project.unassignedID
        }

        let sample = Sample(t: now, tz: reading.tz, idle: reading.idle, app: reading.bundleID, appName: reading.appName,
                            win: reading.title, url: reading.url, proj: project, shot: shot)
        LogWriter.append(sample, to: Paths.logFile(day: reading.day))

        // Once a day: remove screenshots older than the user chose to keep.
        if lastPruneDay != reading.day {
            lastPruneDay = reading.day
            let keepDays = Double(settings.screenshotRetentionDays)
            let cutoff = Timestamp.day(now.addingTimeInterval(-keepDays * 86400), tz: reading.tz)
            let fm = FileManager.default
            for name in (try? fm.contentsOfDirectory(atPath: Paths.screenshots.path)) ?? [] where name.count == 10 && name < cutoff {
                try? fm.removeItem(at: Paths.screenshotDir(day: name))
            }
        }
    }
}
