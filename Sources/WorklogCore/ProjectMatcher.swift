import Foundation

/// Guesses which job a stretch of activity belongs to, from each project's keywords and repository
/// folder name. It only ever suggests: nothing is assigned or switched without the user saying so.
public enum ProjectMatcher {
    public struct Suggestion: Equatable, Sendable {
        public var projectID: String
        /// Active minutes that mention this job.
        public var matches: Int
        /// Active minutes looked at.
        public var total: Int

        public var share: Double { total > 0 ? Double(matches) / Double(total) : 0 }
    }

    /// What the keywords are looked for in: the app name, the window title and the page address.
    static func text(_ sample: Sample) -> String {
        [sample.appName, sample.win, sample.url].compactMap { $0 }.joined(separator: "\n").lowercased()
    }

    /// Active minutes that mention each project (one minute can count for more than one project).
    public static func counts(samples: [Sample], projects: [Project]) -> (byProject: [String: Int], total: Int) {
        var rules: [(id: String, terms: [String])] = []
        for p in projects where !p.archived {
            let terms = p.matchTerms
            if !terms.isEmpty { rules.append((p.id, terms)) }
        }
        var byProject: [String: Int] = [:]
        var total = 0
        for sample in samples where sample.isActive {
            total += 1
            if rules.isEmpty { continue }
            let hay = text(sample)
            for rule in rules {
                if rule.terms.contains(where: { hay.contains($0) }) { byProject[rule.id, default: 0] += 1 }
            }
        }
        return (byProject, total)
    }

    /// The job most of the activity points to; nil when nothing matches or two jobs tie.
    public static func suggest(samples: [Sample], projects: [Project]) -> Suggestion? {
        let found = counts(samples: samples, projects: projects)
        let ranked = found.byProject.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
        guard let best = ranked.first, best.value > 0 else { return nil }
        if ranked.count > 1, ranked[1].value == best.value { return nil }
        return Suggestion(projectID: best.key, matches: best.value, total: found.total)
    }
}

/// Decides when the recorder should stop stamping the current job and wait to hear which job it is.
public enum JobGate {
    /// True when the user is active again after a break of at least `askAfterMinutes`, there is a
    /// question to ask (see `WorklogSettings.asksWhichProject`), and Worklog isn't already waiting.
    /// `lastActivity` nil means no sample today or yesterday: a long absence if there is any history.
    public static func shouldAsk(settings: WorklogSettings, lastActivity: Date?, hasHistory: Bool, now: Date, idle: Int) -> Bool {
        guard settings.asksWhichProject, settings.currentProjectID != Project.unassignedID, idle < 60 else { return false }
        // A break runs from the later of the last recorded input and the last time the user said
        // which project they are on. So answering the question never brings it straight back,
        // however long it had been waiting and whether or not the log has caught up yet.
        var last = lastActivity
        // (`now` can be a moment old by the time this runs, so a choice made just after it still counts.)
        if let chosen = settings.projectChosenAt, chosen <= now.addingTimeInterval(300), chosen > (last ?? .distantPast) { last = chosen }
        guard let last else { return hasHistory }
        return now.timeIntervalSince(last) >= Double(settings.askAfterMinutes) * 60
    }

    /// What the viewer does at a moment the user may have come back (see `returnStep`).
    public enum ReturnStep: Equatable {
        /// Nothing to ask about: asking is off, there is one project, recording is paused, or Worklog is already waiting.
        case nothing
        /// Back after a long enough break: ask which project now.
        case ask
        /// Away from the keyboard: the next key press or mouse movement is the moment to look again.
        case waitForInput
        /// Here and working: look again after this many seconds.
        case checkAgain(after: TimeInterval)
    }

    /// The viewer's quick check, so the question appears the moment the user is back instead of at
    /// the recorder's next once-a-minute sample. It applies the same rule as `shouldAsk`. The app runs
    /// it on unlock, on the first input after being away or after a wake, and on one timer that fires
    /// shortly before a break could be long enough to count (so no break that counts is missed).
    public static func returnStep(settings: WorklogSettings, lastActivity: Date?, hasHistory: Bool, now: Date, idle: Int) -> ReturnStep {
        guard settings.asksWhichProject, settings.currentProjectID != Project.unassignedID,
              !settings.isPaused(at: now) else { return .nothing }
        if idle >= 60 { return .waitForInput }
        if shouldAsk(settings: settings, lastActivity: lastActivity, hasHistory: hasHistory, now: now, idle: idle) { return .ask }
        return .checkAgain(after: max(Double(settings.askAfterMinutes) * 60 - 90, 120))
    }

    /// The moment of the last recorded keyboard or mouse input, from the end of today's or yesterday's log.
    public static func lastActivity(before now: Date, tz: Int) -> Date? {
        for back in [0.0, 86400.0] {
            if let sample = LogReader.lastSample(day: Timestamp.day(now.addingTimeInterval(-back), tz: tz)) {
                return sample.instant
            }
        }
        return nil
    }

    /// Whether anything has ever been recorded.
    public static func hasHistory() -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Paths.logs.path)) ?? []
        return names.contains { $0.hasSuffix(".jsonl") }
    }
}
