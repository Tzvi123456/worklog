import AppKit
import Observation
import SwiftUI
import WorklogCore

enum SidebarSection: String, CaseIterable, Identifiable {
    case timeline = "Timeline", notes = "Notes", reports = "Reports", settings = "Settings"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .timeline: "list.bullet"
        case .notes: "square.and.pencil"
        case .reports: "chart.bar"
        case .settings: "gearshape"
        }
    }
}

/// Something the user turned on that can't work until they grant a permission.
enum TrackingIssue: Equatable {
    case accessibility, screenRecording

    var message: String {
        switch self {
        case .accessibility: "Window titles aren't being recorded: Worklog needs Accessibility access."
        case .screenRecording: "Screenshots aren't being taken: Worklog needs Screen Recording access."
        }
    }

    /// What to do in System Settings. After an update macOS can show Worklog as allowed while no
    /// longer honouring it (the entry belongs to an earlier signature); only removing the entry helps.
    var help: String {
        switch self {
        case .accessibility:
            "Press Grant Access, then turn on Worklog in the list. If it is already on, select it, press the minus (−) button below the list, and press Grant Access again."
        case .screenRecording:
            "Press Grant Access, then turn on Worklog in the list. If it is already on, select it, press the minus (−) button below the list, and press Grant Access again. Then quit and reopen Worklog."
        }
    }

    var kind: Permissions.Kind { self == .accessibility ? .accessibility : .screenRecording }
    var pane: Permissions.Pane { self == .accessibility ? .accessibility : .screenRecording }
}

@MainActor @Observable
final class AppModel {
    // Saving goes through `Store.commit`, which locks the data folder and writes only the fields
    // that changed here on top of what is on disk, so a change an AI agent made a moment ago
    // through the MCP server is never overwritten.
    var settings: WorklogSettings {
        didSet {
            guard settings != oldValue else { return }
            if !syncing {
                let saved = Store.commit(.settings, old: WorklogState(settings: oldValue), new: WorklogState(settings: settings), log: false)
                if saved.settings != settings { syncing = true; settings = saved.settings; syncing = false }
            }
            version += 1
            if settings.pausedUntil != oldValue.pausedUntil { schedulePauseExpiry() }
            // The current job, a pause or the number of jobs changed: show or take away "Which job?".
            if Self.jobKey(settings) != Self.jobKey(oldValue) || settings.askAfterMinutes != oldValue.askAfterMinutes {
                Task { [weak self] in
                    self?.updateJobPrompt()
                    self?.checkForReturn()
                }
            }
        }
    }
    var entries: Entries {
        didSet {
            guard entries != oldValue else { return }
            if !syncing {
                let saved = Store.commit(.entries, old: WorklogState(entries: oldValue), new: WorklogState(entries: entries), log: true)
                if saved.entries != entries { syncing = true; entries = saved.entries; syncing = false }
            }
            version += 1
        }
    }
    /// Customer and internal notes per timesheet entry, and split-off entry groups.
    var timesheet: TimesheetStore {
        didSet {
            guard timesheet != oldValue else { return }
            if !syncing {
                let saved = Store.commit(.timesheet, old: WorklogState(timesheet: oldValue), new: WorklogState(timesheet: timesheet), log: true)
                if saved.timesheet != timesheet { syncing = true; timesheet = saved.timesheet; syncing = false }
            }
            version += 1
        }
    }
    /// True while a value that is already on disk is being put into memory (so it isn't saved again).
    private var syncing = false
    private var watcher: DispatchSourceFileSystemObject?
    /// Bumped whenever sessions may have changed (new samples, edits, settings). Views reload on change.
    private(set) var version = 0

    var section: SidebarSection = .timeline
    var showOnboarding = false
    var permissions = Permissions.quickStatus()
    var opensAtLogin = LoginItem.isOn
    var todayTotal: TimeInterval = 0
    var weekTotal: TimeInterval = 0
    var lastError: String?

    let store = LogStore()
    private var todaySignature: Int64 = -1
    private var pauseTask: Task<Void, Never>?

    /// Sessions from the last two weeks that have no job yet.
    var pending: [WorkSession] = []
    /// Session id → the project its window titles point to.
    var pendingSuggestions: [String: String] = [:]
    private var promptShown = false
    private let returnWatcher = ReturnWatcher()
    private var jobCheckTask: Task<Void, Never>?
    /// "current>suggested" → when the user last turned that suggestion down.
    private var declinedSwitch: [String: Date] = [:]

    init() {
        Paths.ensureDirectories()
        var loaded = WorklogSettings.load()
        loaded.normalize()
        settings = loaded
        entries = Entries.load()
        timesheet = TimesheetStore.load()
        if !FileManager.default.fileExists(atPath: Paths.settings.path) { loaded.save() }
        showOnboarding = !loaded.onboardingDone
        refreshStatus()
        schedulePauseExpiry()
        watchDataFolder()
        // A copy run against another data folder (WORKLOG_DIR, for testing) only looks: it records
        // nothing and asks nothing.
        guard !Paths.isRedirected else { return }
        Recorder.start()
        Updates.start()
        returnWatcher.onSignal = { [weak self] wake in self?.checkForReturn(afterWake: wake) }
        returnWatcher.start()
        // Worklog records only while it is open, so it opens at login unless the user says otherwise.
        // People who set Worklog up before it recorded by itself are switched over once.
        if loaded.onboardingDone, !UserDefaults.standard.bool(forKey: Self.loginItemOfferedKey) {
            UserDefaults.standard.set(true, forKey: Self.loginItemOfferedKey)
            setOpensAtLogin(true)
        }
        Task {
            updateJobPrompt()
            startJobChecks()
            checkForReturn()
        }
    }

    static let loginItemOfferedKey = "loginItemOffered"

    // MARK: Changes made outside the app (by an MCP client)

    private func watchDataFolder() {
        let fd = open(Paths.root.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.reloadFromDisk() } }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    /// Picks up edits another process saved. Files are replaced atomically, so a read never sees half a file.
    func reloadFromDisk() {
        let fm = FileManager.default
        syncing = true
        defer { syncing = false }
        if fm.fileExists(atPath: Paths.entries.path), let disk = JSONFile.load(Entries.self, from: Paths.entries), disk != entries { entries = disk }
        if fm.fileExists(atPath: Paths.timesheet.path), let disk = JSONFile.load(TimesheetStore.self, from: Paths.timesheet), disk != timesheet { timesheet = disk }
        if fm.fileExists(atPath: Paths.settings.path), let disk = JSONFile.load(WorklogSettings.self, from: Paths.settings), disk != settings { settings = disk }
    }

    // MARK: Timesheet entries and notes

    func timesheetEntries(from: Date, to: Date) async -> [TimesheetEntry] {
        let sessions = await sessions(from: from, to: to)
        return Timesheet.entries(sessions: sessions, store: timesheet, settings: settings, calendar: Fmt.calendar)
    }

    func setCustomerNote(_ entryID: String, _ text: String) {
        timesheet.setNote(entryID) { $0.customerNote = text.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    func setInternalNote(_ entryID: String, _ text: String) {
        timesheet.setNote(entryID) { $0.internalNote = text.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    // MARK: Loading

    func sessions(from: Date, to: Date) async -> [WorkSession] {
        await store.sessions(from: from, to: to, settings: settings, entries: entries)
    }

    /// The first day with anything recorded or entered by hand: where "All time" starts in Reports.
    func firstRecordedDay() async -> Date? {
        let logged = await store.earliestDay().flatMap { SessionLoader.date(day: $0, calendar: Fmt.calendar) }
        let manual = entries.manual.map(\.start).min().map { Fmt.calendar.startOfDay(for: $0) }
        return [logged, manual].compactMap { $0 }.min()
    }

    /// Called once a minute while a window or the menu bar panel is visible — never otherwise.
    func tick() async {
        refreshStatus()
        if settings.pausedUntil.map({ $0 <= Date() }) ?? false { settings.pausedUntil = nil }
        let signature = await store.todaySignature()
        if signature != todaySignature {
            todaySignature = signature
            version += 1
        }
        await refreshTotals()
    }

    func refreshTotals() async {
        let cal = Fmt.calendar
        let now = Date()
        let today = cal.startOfDay(for: now)
        let weekStart = Fmt.weekStart(for: now)
        let week = await sessions(from: weekStart, to: cal.date(byAdding: .day, value: 7, to: weekStart) ?? now)
        let counted = week.filter(\.counted)
        weekTotal = counted.reduce(0) { $0 + $1.duration }
        todayTotal = counted.filter { $0.start >= today }.reduce(0) { $0 + $1.duration }

        // Time that has no project yet (only possible when Worklog asks which project it is).
        if multiProject || settings.asksWhichProject {
            let from = cal.date(byAdding: .day, value: -14, to: today) ?? today
            let recent = await sessions(from: from, to: now.addingTimeInterval(60))
            let waiting = recent.filter { $0.unassigned && !$0.deleted && !$0.notWork }
            var guesses: [String: String] = [:]
            for session in waiting {
                if let guess = ProjectMatcher.suggest(samples: session.samples, projects: settings.projects) {
                    guesses[session.id] = guess.projectID
                }
            }
            if waiting != pending { pending = waiting }
            if guesses != pendingSuggestions { pendingSuggestions = guesses }
        } else if !pending.isEmpty {
            pending = []
            pendingSuggestions = [:]
        }
    }

    /// Re-reads what macOS says about permissions and opening at login.
    func refreshStatus() {
        opensAtLogin = LoginItem.isOn
        Task { [weak self] in
            // Off the main thread: the Automation check asks the running browsers.
            let status = await Task.detached(priority: .utility) { Permissions.status() }.value
            guard let self, status != self.permissions else { return }
            self.permissions = status
        }
    }

    // MARK: Recording

    var isPaused: Bool { settings.isPaused() }

    func setOpensAtLogin(_ on: Bool) {
        do {
            try LoginItem.set(on)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        opensAtLogin = LoginItem.isOn
        if on, LoginItem.needsApproval { Permissions.open(.loginItems) }
    }

    func pause(minutes: Int?) {
        var s = settings
        if let minutes {
            s.pausedUntil = Date().addingTimeInterval(Double(minutes) * 60)
            s.pausedIndefinitely = false
        } else {
            s.pausedUntil = nil
            s.pausedIndefinitely = true
        }
        settings = s
    }

    func pause(until date: Date) {
        var s = settings
        s.pausedUntil = date
        s.pausedIndefinitely = false
        settings = s
    }

    func resume() {
        var s = settings
        s.pausedUntil = nil
        s.pausedIndefinitely = false
        settings = s
    }

    /// One-shot wake-up at the end of a timed pause (not a polling timer).
    private func schedulePauseExpiry() {
        pauseTask?.cancel()
        guard let until = settings.pausedUntil, until > Date() else { return }
        pauseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(until.timeIntervalSinceNow + 0.5))
            guard !Task.isCancelled, let self else { return }
            if self.settings.pausedUntil.map({ $0 <= Date() }) ?? false { self.settings.pausedUntil = nil }
        }
    }

    var issue: TrackingIssue? {
        if settings.captureWindowTitles, !permissions.accessibility { return .accessibility }
        if settings.screenshotsEnabled, !permissions.screenRecording { return .screenRecording }
        return nil
    }

    /// Shows macOS's own request for a permission, then re-reads the status.
    func requestPermission(_ kind: Permissions.Kind) {
        Task { [weak self] in
            if kind == .automation {
                // This one waits for the user's answer, so it must not hold the main thread.
                await Task.detached { Permissions.request(.automation) }.value
            } else {
                Permissions.request(kind)
            }
            self?.refreshStatus()
        }
    }

    // MARK: Projects

    var activeProjects: [Project] { settings.activeProjects }
    /// With a single active project the filters and switchers are hidden.
    var multiProject: Bool { settings.activeProjects.count > 1 }
    var currentProject: Project? { project(settings.currentProjectID) }
    /// A project by id. "No project yet" and "Not working" have stand-ins, so they can be shown like any other.
    func project(_ id: String) -> Project? {
        if let project = settings.project(id) { return project }
        if id == Project.unassignedID { return Project.unassigned }
        return id == Project.offID ? Project.off : nil
    }

    /// The user has said they are not working on any project right now.
    var notWorking: Bool { settings.currentProjectID == Project.offID }

    /// Switches the job new activity goes to. If Worklog was waiting to hear which job it is, this is
    /// the answer, so the time held since the break goes to that job too.
    func setCurrentProject(_ id: String) {
        let wasWaiting = settings.currentProjectID == Project.unassignedID
        var s = settings
        s.currentProjectID = id
        if id != Project.unassignedID {
            s.lastJobID = id
            s.projectChosenAt = Date()
        }
        settings = s
        guard wasWaiting, id != Project.unassignedID else { return }
        Task { [weak self] in
            guard let self else { return }
            let held = await self.heldSessions()
            if !held.isEmpty { self.setProject(held, to: id) }
        }
    }

    // MARK: Jobs ("Which job?", time with no job yet, suggestions)

    private static func jobKey(_ s: WorklogSettings) -> String {
        "\(s.currentProjectID)|\(s.isPaused())|\(s.asksWhichProject)|\(s.activeProjects.count)"
    }

    /// Waiting for the user to say which job the new activity is for.
    var awaitingJob: Bool {
        settings.asksWhichProject && !isPaused && settings.currentProjectID == Project.unassignedID
    }

    /// Shows the "Which job?" question when Worklog starts waiting, and takes it away once it is answered.
    func updateJobPrompt() {
        if settings.currentProjectID == Project.unassignedID, !settings.asksWhichProject {
            // Nothing to ask about any more (asking was turned off, or only one project is left).
            var s = settings
            s.normalize()
            settings = s
            return
        }
        if awaitingJob {
            if !promptShown {
                promptShown = true
                // A moment after the user is back, so the question is seen to arrive.
                JobPromptController.shared.show(.whichJob, model: self, after: JobPromptController.arrivalDelay)
            }
        } else {
            promptShown = false
            JobPromptController.shared.close(.whichJob)
        }
    }

    /// Asks "Which project?" the moment the user is back after a break, instead of at the recorder's
    /// next once-a-minute sample. Runs only at the moments `ReturnWatcher` points out (unlock, the
    /// first input after being away or after a wake, and its occasional timer), never on a loop.
    /// The recorder applies the same rule each minute, for the cases this can't see.
    func checkForReturn(afterWake: Bool = false) {
        returnWatcher.stop()
        guard !Paths.isRedirected else { return }
        // A Mac also wakes by itself, and waking resets the idle clock, so a wake is not proof that
        // anyone is there. It only means: wait for real input.
        if afterWake {
            returnWatcher.waitForInput()
            return
        }
        // Nobody is asked at the lock screen. Unlocking brings us back here.
        guard returnWatcher.screenIsUnlocked() else { return }
        let now = Date()
        let idle = Int(ReturnWatcher.idleSeconds())
        let step = JobGate.returnStep(settings: settings,
                                      lastActivity: JobGate.lastActivity(before: now, tz: TimeZone.current.secondsFromGMT(for: now)),
                                      hasHistory: JobGate.hasHistory(), now: now, idle: idle)
        switch step {
        case .nothing:
            // Still unanswered from before the screen was locked: bring the question in afresh, so
            // it reads as asked now and not as something left over among the windows.
            if awaitingJob, returnWatcher.justUnlocked, JobPromptController.shared.isOnScreen(.whichJob) {
                JobPromptController.shared.show(.whichJob, model: self, after: JobPromptController.arrivalDelay)
            }
        case .ask:
            // The same change the recorder makes: new time is held until the question is answered.
            var s = settings
            s.lastJobID = s.currentProjectID
            s.currentProjectID = Project.unassignedID
            settings = s
        case .waitForInput:
            returnWatcher.waitForInput()
        case .checkAgain(let seconds):
            returnWatcher.check(after: seconds)
        }
    }

    /// The answer to "Which job?": new activity goes to this job, and so does the time held since the break.
    func chooseJob(_ id: String) { setCurrentProject(id) }

    /// The no-job-yet sessions of this sitting: the one still running, plus pieces cut off it at midnight.
    private func heldSessions() async -> [WorkSession] {
        let now = Date()
        let recent = await sessions(from: now.addingTimeInterval(-2 * 86400), to: now.addingTimeInterval(60))
        let waiting = recent.filter { $0.unassigned && !$0.deleted && !$0.notWork }.sorted { $0.end > $1.end }
        guard let latest = waiting.first,
              now.timeIntervalSince(latest.end) <= Double(settings.idleThresholdMinutes) * 60 + 120 else { return [] }
        var held = [latest]
        for session in waiting.dropFirst() {
            guard let earliest = held.last, abs(earliest.start.timeIntervalSince(session.end)) < 1 else { break }
            held.append(session)
        }
        return held
    }

    var pendingTotal: TimeInterval { pending.reduce(0) { $0 + $1.duration } }

    /// The one job every waiting session looks like, when they all agree.
    var pendingCommonSuggestion: Project? {
        guard !pending.isEmpty else { return nil }
        let ids = Set(pending.map { pendingSuggestions[$0.id] ?? "" })
        guard ids.count == 1, let id = ids.first, !id.isEmpty else { return nil }
        return settings.project(id)
    }

    func assignPending(to projectID: String) { setProject(pending, to: projectID) }

    /// Gives each waiting session the job it looks like; sessions without a suggestion stay waiting.
    func assignPendingAsSuggested() {
        var e = entries
        for s in pending where !s.isManual {
            if let id = pendingSuggestions[s.id] { e.update(s.anchor) { $0.projectID = id } }
        }
        entries = e
    }

    /// The job the last few minutes point to, for the "Which job?" question.
    func currentSuggestion() async -> String? {
        let recent = await store.samples(since: Date().addingTimeInterval(-15 * 60))
        return ProjectMatcher.suggest(samples: recent, projects: settings.activeProjects)?.projectID
    }

    private func startJobChecks() {
        jobCheckTask?.cancel()
        jobCheckTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                await self?.checkJobMismatch()
            }
        }
    }

    /// Every few minutes: if what is on screen points to another job, offer to switch. It never
    /// switches by itself, and a suggestion that was turned down isn't repeated for two hours.
    func checkJobMismatch() async {
        // With one project there is still something to suggest while the user is "not working".
        guard settings.suggestSwitch, multiProject || notWorking, !isPaused,
              settings.currentProjectID != Project.unassignedID else { return }
        let current = settings.currentProjectID
        let recent = await store.samples(since: Date().addingTimeInterval(-10 * 60))
        let found = ProjectMatcher.counts(samples: recent, projects: settings.activeProjects)
        guard found.total >= 5,
              let guess = ProjectMatcher.suggest(samples: recent, projects: settings.activeProjects),
              guess.projectID != current, guess.share >= 0.6,
              (found.byProject[current] ?? 0) * 2 < guess.matches,
              settings.currentProjectID == current else { return }
        let key = current + ">" + guess.projectID
        if let asked = declinedSwitch[key], Date().timeIntervalSince(asked) < 2 * 3600 { return }
        declinedSwitch[key] = Date()
        JobPromptController.shared.show(.switchTo(guess.projectID), model: self)
    }

    // MARK: Edits (stored as overlays; raw logs are never touched)

    func rename(_ session: WorkSession, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if session.isManual {
            guard !trimmed.isEmpty else { return }
            updateManual(session) { $0.title = trimmed }
        } else {
            entries.update(session.anchor) { $0.title = (trimmed.isEmpty || trimmed == session.autoTitle) ? nil : trimmed }
        }
    }

    func setProject(_ sessions: [WorkSession], to projectID: String) {
        var e = entries
        for s in sessions {
            if s.isManual {
                if let i = e.manual.firstIndex(where: { "m-" + $0.id == s.id }) { e.manual[i].projectID = projectID }
            } else {
                e.update(s.anchor) { $0.projectID = projectID }
            }
        }
        entries = e
    }

    func setBillable(_ session: WorkSession, _ billable: Bool) {
        if session.isManual { updateManual(session) { $0.billable = billable } }
        else { entries.update(session.anchor) { $0.billable = billable ? nil : false } }
    }

    func setInvoiced(_ sessions: [WorkSession], _ invoiced: Bool) {
        var e = entries
        for s in sessions {
            if s.isManual {
                if let i = e.manual.firstIndex(where: { "m-" + $0.id == s.id }) { e.manual[i].invoiced = invoiced }
            } else {
                e.update(s.anchor) { $0.invoiced = invoiced ? true : nil }
            }
        }
        entries = e
    }

    func setNotWork(_ session: WorkSession, _ notWork: Bool) {
        guard !session.isManual else { return }
        entries.update(session.anchor) { $0.notWork = notWork ? true : nil }
    }

    /// Deleting hides a session everywhere. Raw samples are untouched, so it can be restored.
    func delete(_ sessions: [WorkSession]) {
        var e = entries
        for s in sessions {
            if s.isManual { e.manual.removeAll { "m-" + $0.id == s.id } }
            else { e.update(s.anchor) { $0.deleted = true } }
        }
        entries = e
    }

    func restore(_ session: WorkSession) {
        entries.update(session.anchor) { $0.deleted = nil }
    }

    func addPayment(_ payment: Payment) { entries.payments.append(payment) }
    func deletePayment(_ payment: Payment) { entries.payments.removeAll { $0.id == payment.id } }

    func split(_ session: WorkSession, at date: Date) {
        guard !session.isManual, date > session.start, date < session.end else { return }
        var e = entries
        if !e.splits.contains(date) { e.splits.append(date) }
        // If the end was adjusted, it now belongs to the second half.
        if let end = e.edit(for: session.anchor)?.end {
            e.update(session.anchor) { $0.end = nil }
            e.update(date) { $0.end = end }
        }
        entries = e
    }

    func adjust(_ session: WorkSession, start: Date, end: Date) {
        guard end > start else { return }
        if session.isManual { updateManual(session) { $0.start = start; $0.end = end } }
        else { entries.update(session.anchor) { $0.start = start; $0.end = end } }
    }

    /// Removes every edit on the session (and the split that created it, if any).
    func resetToAutomatic(_ session: WorkSession) {
        guard !session.isManual else { return }
        var e = entries
        e.edits[Entries.key(session.anchor)] = nil
        e.splits.removeAll { Entries.key($0) == Entries.key(session.anchor) }
        entries = e
    }

    func manualEntry(for session: WorkSession) -> ManualEntry? {
        entries.manual.first { "m-" + $0.id == session.id }
    }

    func saveManual(_ entry: ManualEntry) {
        if let i = entries.manual.firstIndex(where: { $0.id == entry.id }) { entries.manual[i] = entry }
        else { entries.manual.append(entry) }
    }

    private func updateManual(_ session: WorkSession, _ change: (inout ManualEntry) -> Void) {
        guard let i = entries.manual.firstIndex(where: { "m-" + $0.id == session.id }) else { return }
        change(&entries.manual[i])
    }

    // MARK: Screenshots

    func screenshotURL(for sample: Sample) -> URL? {
        sample.shot.map { Paths.screenshot(day: sample.day, name: $0) }
    }
}
