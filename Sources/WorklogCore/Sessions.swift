import Foundation

/// Decides which project a sample belongs to.
///
/// Today this is the "current project" stamped on the sample by the recorder. Auto-assignment
/// rules (window title / URL / repo path → project) can be added later as another conformance
/// without touching the sample format or the session logic.
public protocol ProjectResolver: Sendable {
    func projectID(for sample: Sample) -> String?
}

/// Uses the project stamped on the sample at capture time; unknown or missing IDs fall back to the default.
public struct StampedProjectResolver: ProjectResolver {
    public var knownProjects: Set<String>
    public var defaultProjectID: String

    public init(knownProjects: Set<String>, defaultProjectID: String) {
        self.knownProjects = knownProjects
        self.defaultProjectID = defaultProjectID
    }

    public func projectID(for sample: Sample) -> String? {
        // Recorded while Worklog was waiting to hear which project it was, or while not working.
        if sample.proj == Project.unassignedID || sample.proj == Project.offID { return sample.proj }
        if let p = sample.proj, knownProjects.contains(p) { return p }
        return defaultProjectID
    }
}

/// A session derived purely from raw samples (before user edits are applied).
public struct RawSession: Equatable, Sendable {
    /// Stable identity: the automatic start of this piece.
    public var anchor: Date
    public var start: Date
    public var end: Date
    public var projectID: String?
    /// Every sample (active or idle) whose timestamp falls inside the session.
    public var samples: [Sample]
    /// True when this piece begins at a user-added split point.
    public var startsAtUserSplit: Bool

    public var duration: TimeInterval { end.timeIntervalSince(start) }
}

/// The session rules.
///
/// - A sample is *active* if `idle < 60`; its activity instant is `t - idle`.
/// - Consecutive activity instants no more than `threshold` apart are joined, and the gap counts as work.
/// - A longer gap ends the session at the last activity instant (+1 minute, so one active minute = 1 min).
/// - A change of project starts a new session even without an idle gap.
/// - Sessions are split at local midnight and at user-added split points.
public enum SessionBuilder {
    public static let activeMinute: TimeInterval = 60

    public static func build(samples: [Sample], threshold: TimeInterval, resolver: ProjectResolver,
                             splits: [Date] = [], calendar: Calendar = .current) -> [RawSession] {
        let sorted = samples.sorted { $0.t < $1.t }

        // 1. Join activity instants into runs.
        var runs: [(start: Date, end: Date, proj: String?)] = []
        var cur: (first: Date, last: Date, proj: String?)?
        for s in sorted where s.isActive {
            let instant = s.instant
            let proj = resolver.projectID(for: s)
            guard let c = cur else { cur = (instant, instant, proj); continue }
            if instant.timeIntervalSince(c.last) > threshold {
                runs.append((c.first, c.last.addingTimeInterval(activeMinute), c.proj))
                cur = (instant, instant, proj)
            } else if proj != c.proj {
                // Project switch without an idle gap: the previous session runs up to the switch.
                let boundary = max(instant, c.last)
                if boundary > c.first { runs.append((c.first, boundary, c.proj)) }
                cur = (boundary, boundary, proj)
            } else {
                cur = (c.first, max(c.last, instant), c.proj)
            }
        }
        if let c = cur { runs.append((c.first, c.last.addingTimeInterval(activeMinute), c.proj)) }

        // 2. Cut each run at midnights and user splits, and hand each piece its samples.
        let userSplits = Set(splits)
        var result: [RawSession] = []
        var cursor = 0
        for run in runs {
            var cuts: [Date] = splits.filter { $0 > run.start && $0 < run.end }
            var midnight = calendar.startOfDay(for: run.start)
            while let next = calendar.date(byAdding: .day, value: 1, to: midnight), next < run.end {
                if next > run.start { cuts.append(next) }
                midnight = next
            }
            let bounds = [run.start] + Array(Set(cuts)).sorted() + [run.end]
            for i in 0..<(bounds.count - 1) {
                let (a, b) = (bounds[i], bounds[i + 1])
                while cursor < sorted.count, sorted[cursor].t < a { cursor += 1 }
                var j = cursor
                while j < sorted.count, sorted[j].t < b { j += 1 }
                result.append(RawSession(anchor: a, start: a, end: b, projectID: run.proj,
                                         samples: Array(sorted[cursor..<j]),
                                         startsAtUserSplit: userSplits.contains(a)))
                cursor = j
            }
        }
        return result
    }
}

/// A session as shown to the user: raw session + overlays, or a manual entry.
public struct WorkSession: Identifiable, Equatable, Sendable {
    public var id: String
    public var anchor: Date
    public var start: Date
    public var end: Date
    public var isManual: Bool
    public var projectID: String
    public var autoTitle: String
    public var customTitle: String?
    public var billable: Bool
    public var invoiced: Bool
    public var notWork: Bool
    public var deleted: Bool
    public var edited: Bool
    public var samples: [Sample]

    public var title: String { customTitle ?? autoTitle }
    public var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }
    /// Recorded before a job was chosen. It is shown, but it is in no total and no timesheet entry
    /// until it is given a job.
    public var unassigned: Bool { projectID == Project.unassignedID }
    /// Recorded while the user was not working on any project.
    public var off: Bool { projectID == Project.offID }
    /// Counts toward totals.
    public var counted: Bool { !notWork && !deleted && !unassigned && !off }
}

public struct AppUsage: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var seconds: TimeInterval

    public init(id: String, name: String, seconds: TimeInterval) {
        self.id = id; self.name = name; self.seconds = seconds
    }
}

public enum SessionOverlay {
    /// Applies the user's edits to raw sessions and adds manual entries. Result is sorted by start.
    /// Sessions of `unpaidProjects` (personal projects) are non-billable unless marked otherwise.
    public static func apply(raw: [RawSession], entries: Entries, defaultProjectID: String,
                             knownProjects: Set<String>, unpaidProjects: Set<String> = []) -> [WorkSession] {
        func valid(_ id: String?) -> String? {
            id.flatMap { $0 == Project.unassignedID || $0 == Project.offID || knownProjects.contains($0) ? $0 : nil }
        }

        var out: [WorkSession] = []
        out.reserveCapacity(raw.count + entries.manual.count)
        for r in raw {
            let edit = entries.edit(for: r.anchor)
            var start = r.start, end = r.end, samples = r.samples
            if let s = edit?.start { start = s }
            if let e = edit?.end { end = e }
            if end <= start { end = start.addingTimeInterval(60) }
            if start != r.start || end != r.end { samples = samples.filter { $0.t >= start && $0.t < end } }
            let projectID = valid(edit?.projectID) ?? valid(r.projectID) ?? defaultProjectID
            out.append(WorkSession(
                id: "a-" + Entries.key(r.anchor), anchor: r.anchor, start: start, end: end, isManual: false,
                projectID: projectID,
                autoTitle: autoTitle(for: r.samples), customTitle: edit?.title,
                billable: edit?.billable ?? !unpaidProjects.contains(projectID), invoiced: edit?.invoiced ?? false,
                notWork: edit?.notWork ?? false, deleted: edit?.deleted ?? false,
                edited: (edit?.changesContent ?? false) || r.startsAtUserSplit,
                samples: samples))
        }
        for m in entries.manual {
            out.append(WorkSession(
                id: "m-" + m.id, anchor: m.start, start: m.start, end: max(m.end, m.start), isManual: true,
                projectID: valid(m.projectID) ?? defaultProjectID,
                autoTitle: m.title.isEmpty ? "Manual entry" : m.title, customTitle: nil,
                billable: m.billable, invoiced: m.invoiced, notWork: false, deleted: false, edited: false, samples: []))
        }
        return out.sorted { $0.start < $1.start }
    }

    /// "App — Window title" from the dominant app and its dominant window.
    public static func autoTitle(for samples: [Sample]) -> String {
        let pool = samples.contains(where: \.isActive) ? samples.filter(\.isActive) : samples
        guard !pool.isEmpty else { return "Work session" }
        var apps: [String: Int] = [:]
        for s in pool { apps[s.app ?? s.displayApp, default: 0] += 1 }
        guard let top = apps.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key else { return "Work session" }
        let inApp = pool.filter { ($0.app ?? $0.displayApp) == top }
        let name = inApp.first?.displayApp ?? top
        var wins: [String: Int] = [:]
        for s in inApp { if let w = s.win?.trimmingCharacters(in: .whitespacesAndNewlines), !w.isEmpty { wins[w, default: 0] += 1 } }
        if let win = wins.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key, win != name {
            return "\(name) — \(win)"
        }
        return name
    }

    /// Time per app: each sample attributes its minute to its frontmost app, scaled to the session duration.
    public static func appBreakdown(_ session: WorkSession) -> [AppUsage] {
        appBreakdown(samples: session.samples, total: session.duration)
    }

    public static func appBreakdown(samples: [Sample], total: TimeInterval) -> [AppUsage] {
        guard !samples.isEmpty, total > 0 else { return [] }
        var counts: [String: (name: String, n: Int)] = [:]
        for s in samples {
            let key = s.app ?? s.displayApp
            counts[key] = (s.displayApp, (counts[key]?.n ?? 0) + 1)
        }
        let per = total / Double(samples.count)
        return counts.map { AppUsage(id: $0.key, name: $0.value.name, seconds: Double($0.value.n) * per) }
            .sorted { ($0.seconds, $1.name) > ($1.seconds, $0.name) }
    }
}

public enum ReportMath {
    /// Rounds to the nearest increment (0 = no rounding). Non-zero time never rounds down to zero.
    public static func round(_ seconds: TimeInterval, toMinutes increment: Int) -> TimeInterval {
        guard increment > 0, seconds > 0 else { return seconds }
        let step = Double(increment) * 60
        return max(step, (seconds / step).rounded() * step)
    }

    /// `2:35` (hours:minutes).
    public static func hm(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return "\(minutes / 60):" + (minutes % 60 < 10 ? "0" : "") + "\(minutes % 60)"
    }
}
