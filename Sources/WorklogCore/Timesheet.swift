import Foundation

/// The two notes on a timesheet entry.
public struct EntryNote: Codable, Equatable, Sendable {
    /// What goes to the client.
    public var customerNote: String?
    /// Private; never part of the Timesheet export.
    public var internalNote: String?

    public init(customerNote: String? = nil, internalNote: String? = nil) {
        self.customerNote = customerNote; self.internalNote = internalNote
    }

    public var isEmpty: Bool { (customerNote ?? "").isEmpty && (internalNote ?? "").isEmpty }
}

/// `timesheet.json`: notes per timesheet entry, and which sessions were split off into their own entry.
public struct TimesheetStore: Codable, Equatable, Sendable {
    /// Keyed by timesheet entry id.
    public var notes: [String: EntryNote] = [:]
    /// Session id → group label. A session without a label belongs to the day's main entry for
    /// its project; sessions sharing a label form a separate entry.
    public var groups: [String: String] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        notes = try c.decodeIfPresent([String: EntryNote].self, forKey: .notes) ?? [:]
        groups = try c.decodeIfPresent([String: String].self, forKey: .groups) ?? [:]
    }

    public static func load() -> TimesheetStore { JSONFile.load(TimesheetStore.self, from: Paths.timesheet) ?? TimesheetStore() }
    public func save() { JSONFile.save(self, to: Paths.timesheet) }

    public mutating func setNote(_ id: String, _ change: (inout EntryNote) -> Void) {
        var n = notes[id] ?? EntryNote()
        change(&n)
        if n.customerNote?.isEmpty ?? false { n.customerNote = nil }
        if n.internalNote?.isEmpty ?? false { n.internalNote = nil }
        notes[id] = n.isEmpty ? nil : n
    }
}

/// Identity of a timesheet entry: local day + project + billable, plus a label for split-off groups.
public struct EntryKey: Hashable, Sendable {
    public var day: String
    public var projectID: String
    public var billable: Bool
    public var group: String?

    public init(day: String, projectID: String, billable: Bool, group: String? = nil) {
        self.day = day; self.projectID = projectID; self.billable = billable; self.group = group
    }

    /// `2026-12-04_default_b` or `2026-12-04_default_b_2`.
    public var id: String { "\(day)_\(projectID)_\(billable ? "b" : "n")" + (group.map { "_" + $0 } ?? "") }

    public init?(id: String) {
        let parts = id.split(separator: "_", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 || parts.count == 4, parts[0].count == 10, parts[2] == "b" || parts[2] == "n" else { return nil }
        day = parts[0]; projectID = parts[1]; billable = parts[2] == "b"; group = parts.count == 4 ? parts[3] : nil
    }
}

public enum EntryCheck: String, CaseIterable, Sendable {
    case missingNote = "missing_note"
    case under15Minutes = "under_15_min"
    case toolNameInNote = "tool_name_in_note"

    public var label: String {
        switch self {
        case .missingNote: "No customer note"
        case .under15Minutes: "Under 15 min"
        case .toolNameInNote: "Tool name in note"
        }
    }
}

public enum InvoicedState: String, Sendable {
    case no, partial, yes
}

/// One billable block: what gets copied into the client's timesheet.
public struct TimesheetEntry: Identifiable, Equatable, Sendable {
    public var key: EntryKey
    public var sessions: [WorkSession]
    public var customerNote: String
    public var internalNote: String
    /// App and tool names found in the customer note.
    public var toolNames: [String]

    public var id: String { key.id }
    public var day: String { key.day }
    public var projectID: String { key.projectID }
    public var billable: Bool { key.billable }
    public var start: Date { sessions.map(\.start).min() ?? .distantPast }
    public var end: Date { sessions.map(\.end).max() ?? .distantPast }
    /// Worked time: the sum of the sessions (not end minus start).
    public var seconds: TimeInterval { sessions.reduce(0) { $0 + $1.duration } }
    public var roundedSeconds6: TimeInterval { ReportMath.round(seconds, toMinutes: 6) }
    public var invoiced: InvoicedState {
        let n = sessions.filter(\.invoiced).count
        return n == 0 ? .no : (n == sessions.count ? .yes : .partial)
    }

    public var checks: [EntryCheck] {
        var out: [EntryCheck] = []
        if customerNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(.missingNote) }
        if seconds < 15 * 60 { out.append(.under15Minutes) }
        if !toolNames.isEmpty { out.append(.toolNameInNote) }
        return out
    }
}

public enum Timesheet {
    public static func day(_ date: Date, calendar: Calendar = .current) -> String {
        Timestamp.day(date, tz: calendar.timeZone.secondsFromGMT(for: date))
    }

    public static func key(for session: WorkSession, store: TimesheetStore, calendar: Calendar = .current) -> EntryKey {
        EntryKey(day: day(session.start, calendar: calendar), projectID: session.projectID, billable: session.billable,
                 group: store.groups[session.id])
    }

    /// Groups counted sessions into timesheet entries, oldest first.
    public static func entries(sessions: [WorkSession], store: TimesheetStore, settings: WorklogSettings,
                               calendar: Calendar = .current) -> [TimesheetEntry] {
        var grouped: [EntryKey: [WorkSession]] = [:]
        for s in sessions where s.counted { grouped[key(for: s, store: store, calendar: calendar), default: []].append(s) }
        let ignore = ToolNames.exceptions(settings)
        return grouped.map { key, list in
            let note = store.notes[key.id]
            let customer = note?.customerNote ?? ""
            var apps = Set<String>()
            for s in list { for sample in s.samples { if let n = sample.appName { apps.insert(n) } } }
            return TimesheetEntry(key: key, sessions: list.sorted { $0.start < $1.start }, customerNote: customer,
                                  internalNote: note?.internalNote ?? "",
                                  toolNames: ToolNames.find(in: customer, extra: apps, ignoring: ignore))
        }
        .sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }
}

/// Finds app and tool names in a note meant for a customer.
public enum ToolNames {
    /// Names that are unmistakably tools; matched as whole words, ignoring case.
    public static let distinctive = [
        "Safari", "Chrome", "Google Chrome", "Firefox", "Xcode", "VS Code", "VSCode", "Visual Studio Code", "Visual Studio",
        "Claude", "ChatGPT", "Gemini", "Copilot", "OpenAI", "Figma", "Slack", "Zoom", "Notion", "iTerm", "GitHub", "GitLab",
        "Jira", "Postman", "Docker", "Finder", "TablePlus", "Android Studio", "IntelliJ", "PyCharm", "WebStorm", "Photoshop",
        "Illustrator", "Excel", "PowerPoint", "Outlook", "Microsoft Word", "Google Docs", "Google Sheets", "Sublime Text",
        "Activity Monitor", "System Settings", "Worklog",
    ]
    /// Names that are also ordinary words; matched only with this exact capitalisation and not
    /// at the start of a sentence ("Fixed a calendar conflict" is fine, "used Calendar" is flagged).
    public static let ordinary = [
        "Code", "Cursor", "Sketch", "Teams", "Terminal", "Simulator", "Word", "Notes", "Mail", "Calendar", "Preview",
        "Messages", "Music", "Photos", "Maps", "Reminders", "Pages", "Numbers", "Keynote", "Books", "Contacts", "Home",
        "News", "Stocks", "Shortcuts", "Arc", "Edge", "Warp", "Linear", "Things", "Bear", "Craft", "Spark", "Zed", "Nova",
        "Tower", "Fork", "Dash", "Console", "Meet", "Drive", "Make",
    ]

    /// Project and client names are never treated as tool names, plus anything listed in Settings.
    public static func exceptions(_ settings: WorklogSettings) -> Set<String> {
        var out = Set(settings.toolNameExceptions.map { $0.lowercased() })
        for p in settings.projects { out.insert(p.name.lowercased()); out.insert(p.client.lowercased()) }
        return out
    }

    private static func isWordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber }

    /// Ranges where `name` appears as a whole word.
    private static func occurrences(of name: String, in text: String, caseSensitive: Bool) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        var from = text.startIndex
        while from < text.endIndex,
              let r = text.range(of: name, options: caseSensitive ? [] : [.caseInsensitive], range: from..<text.endIndex) {
            let beforeOK = r.lowerBound == text.startIndex || !isWordChar(text[text.index(before: r.lowerBound)])
            let afterOK = r.upperBound == text.endIndex || !isWordChar(text[r.upperBound])
            if beforeOK, afterOK { found.append(r) }
            from = r.upperBound
        }
        return found
    }

    private static func startsSentence(_ index: String.Index, in text: String) -> Bool {
        var i = index
        while i > text.startIndex {
            i = text.index(before: i)
            let c = text[i]
            if c.isWhitespace { continue }
            return c == "." || c == ";" || c == ":" || c == "!" || c == "?"
        }
        return true
    }

    /// The tool names found in `note`. `extra` are app names seen in the tracked activity.
    public static func find(in note: String, extra: Set<String> = [], ignoring: Set<String> = []) -> [String] {
        guard !note.isEmpty else { return [] }
        var hits: [String] = []
        let ordinarySet = Set(ordinary)
        var strong = distinctive
        var weak = ordinary
        for name in extra.sorted() where name.count >= 3 {
            if ordinarySet.contains(name) || distinctive.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { continue }
            // An unknown single lowercase-able word is treated like an ordinary word unless it has
            // an unusual shape (inner capitals or digits), which marks a product name.
            let unusual = name.dropFirst().contains(where: { $0.isUppercase || $0.isNumber }) || name.contains(" ")
            if unusual || name.count >= 6 { strong.append(name) } else { weak.append(name) }
        }
        for name in strong where !ignoring.contains(name.lowercased()) {
            if !occurrences(of: name, in: note, caseSensitive: false).isEmpty { hits.append(name) }
        }
        for name in weak where !ignoring.contains(name.lowercased()) {
            if occurrences(of: name, in: note, caseSensitive: true).contains(where: { !startsSentence($0.lowerBound, in: note) }) {
                hits.append(name)
            }
        }
        // "Visual Studio Code" also contains "Visual Studio" and "Code": report the longest only.
        return hits.filter { h in !hits.contains { $0 != h && $0.range(of: h, options: .caseInsensitive) != nil } }
    }

    /// Removes tool names from a draft (used by the local note suggester).
    public static func scrub(_ text: String, extra: Set<String> = [], ignoring: Set<String> = []) -> String {
        var out = text
        for _ in 0..<4 {
            let names = find(in: out, extra: extra, ignoring: ignoring)
            if names.isEmpty { break }
            for name in names.sorted(by: { $0.count > $1.count }) {
                out = out.replacingOccurrences(of: name, with: "", options: .caseInsensitive)
            }
        }
        while out.contains("  ") { out = out.replacingOccurrences(of: "  ", with: " ") }
        // A removed name can leave separators behind ("Events — — Draft", "and — Draft").
        for _ in 0..<3 {
            for sep in ["—", "–", "-", "|", "/"] {
                out = out.replacingOccurrences(of: "\(sep) \(sep) ", with: "\(sep) ")
                for lead in ["and ", ", ", "on "] { out = out.replacingOccurrences(of: "\(lead)\(sep) ", with: lead) }
                for tail in [",", ".", " and"] { out = out.replacingOccurrences(of: " \(sep)\(tail)", with: tail) }
            }
        }
        out = out.replacingOccurrences(of: " ,", with: ",").replacingOccurrences(of: " .", with: ".")
        // A removed name can also leave its little words behind: "the page in." → "the page.",
        // "in and." → ".". Only when the text actually lost a name, so a note is never reworded otherwise.
        if out != text {
            for _ in 0..<3 {
                out = out.replacingOccurrences(of: #"\s+(in|with|using|via|through|on|and|or|from)(?=\s*(?:[.,;!?]|$))"#,
                                               with: "", options: [.regularExpression, .caseInsensitive])
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Builds sessions for a date range straight from the daily logs (shared by the app, the exporter and MCP).
public enum SessionLoader {
    /// Sessions that start in `[from, to)`, including deleted and not-work ones (check `counted`).
    /// Reads the logs covering the range plus a day either side for midnight crossings.
    public static func sessions(from: Date, to: Date, settings: WorklogSettings, entries: Entries,
                                calendar: Calendar = .current,
                                read: (String) -> [Sample] = LogReader.read(day:)) -> [WorkSession] {
        var day = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: from)) ?? from
        let last = calendar.date(byAdding: .day, value: 1, to: to) ?? to
        var all: [Sample] = []
        while day <= last {
            all.append(contentsOf: read(Timestamp.day(day, tz: calendar.timeZone.secondsFromGMT(for: day))))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        let known = Set(settings.projects.map(\.id))
        let resolver = StampedProjectResolver(knownProjects: known, defaultProjectID: settings.defaultProjectID)
        let raw = SessionBuilder.build(samples: all, threshold: Double(settings.idleThresholdMinutes) * 60,
                                       resolver: resolver, splits: entries.splits, calendar: calendar)
        return SessionOverlay.apply(raw: raw, entries: entries, defaultProjectID: settings.defaultProjectID, knownProjects: known,
                                    unpaidProjects: settings.unpaidProjectIDs)
            .filter { $0.start >= from && $0.start < to }
    }

    /// Parses `2026-12-04` as the start of that local day.
    public static func date(day: String, calendar: Calendar = .current) -> Date? {
        let p = day.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, day.count == 10 else { return nil }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    public static func entries(from: Date, to: Date, state: WorklogState, calendar: Calendar = .current) -> [TimesheetEntry] {
        let s = sessions(from: from, to: to, settings: state.settings, entries: state.entries, calendar: calendar)
        return Timesheet.entries(sessions: s, store: state.timesheet, settings: state.settings, calendar: calendar)
    }
}

/// Changes to sessions, shared by the app and the agent interface.
extension Entries {
    public mutating func setProject(_ s: WorkSession, _ projectID: String) {
        if s.isManual {
            if let i = manual.firstIndex(where: { "m-" + $0.id == s.id }) { manual[i].projectID = projectID }
        } else {
            update(s.anchor) { $0.projectID = projectID }
        }
    }

    public mutating func setBillable(_ s: WorkSession, _ billable: Bool) {
        if s.isManual {
            if let i = manual.firstIndex(where: { "m-" + $0.id == s.id }) { manual[i].billable = billable }
        } else {
            update(s.anchor) { $0.billable = billable ? nil : false }
        }
    }

    public mutating func setInvoiced(_ s: WorkSession, _ invoiced: Bool) {
        if s.isManual {
            if let i = manual.firstIndex(where: { "m-" + $0.id == s.id }) { manual[i].invoiced = invoiced }
        } else {
            update(s.anchor) { $0.invoiced = invoiced ? true : nil }
        }
    }
}

/// The human-readable CSVs (dates as MM/DD/YYYY, 12-hour times), in the same style as the original export.
public enum SimpleCSV {
    public static func field(_ s: String) -> String {
        s.contains(where: { ",\"\n\r".contains($0) }) || s.hasPrefix(" ") || s.hasSuffix(" ")
            ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }

    private static func formatter(_ format: String, _ calendar: Calendar) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = format
        return f
    }

    public static let timesheetHeader = ["Date", "Client", "Project", "Start", "End", "Duration", "Hours", "Billable", "Invoiced", "Customer note", "Issues"]

    /// One row per timesheet entry: the file to copy into the client's timesheet.
    public static func timesheet(_ entries: [TimesheetEntry], settings: WorklogSettings, calendar: Calendar = .current) -> String {
        let day = formatter("MM/dd/yyyy", calendar), time = formatter("h:mm a", calendar)
        var rows = [timesheetHeader.joined(separator: ",")]
        for e in entries {
            let p = settings.project(e.projectID)
            rows.append([
                day.string(from: e.start), p?.client ?? "", p?.name ?? e.projectID, time.string(from: e.start),
                time.string(from: e.end), ReportMath.hm(e.seconds), String(format: "%.2f", e.seconds / 3600),
                e.billable ? "Yes" : "No", e.invoiced == .yes ? "Yes" : (e.invoiced == .partial ? "Partial" : "No"),
                e.customerNote, e.checks.map(\.label).joined(separator: "; "),
            ].map(field).joined(separator: ","))
        }
        return "\u{FEFF}" + rows.joined(separator: "\r\n") + "\r\n"
    }

    /// One row per session, like the app's original CSV export (for agents; the app keeps its own).
    public static func sessions(_ sessions: [WorkSession], settings: WorklogSettings, calendar: Calendar = .current) -> String {
        let day = formatter("MM/dd/yyyy", calendar), time = formatter("h:mm a", calendar)
        var rows = ["Project,Client,Date,Start,End,Description,Duration,Hours,Billable,Invoiced"]
        for project in settings.projects {
            for s in sessions where s.counted && s.projectID == project.id {
                rows.append([
                    project.name, project.client, day.string(from: s.start), time.string(from: s.start), time.string(from: s.end),
                    s.title, ReportMath.hm(s.duration), String(format: "%.2f", s.duration / 3600),
                    s.billable ? "Yes" : "No", s.invoiced ? "Yes" : "No",
                ].map(field).joined(separator: ","))
            }
        }
        return rows.joined(separator: "\n") + "\n"
    }
}
