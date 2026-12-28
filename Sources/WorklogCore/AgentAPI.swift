import Foundation
import ImageIO

/// The tools an AI agent can call through the MCP server. Kept in the core library, free of any
/// MCP dependency, so the behaviour is unit-tested and the server is only a thin adapter.
public enum AgentAPI {
    public struct Tool: Sendable {
        public var name: String
        public var description: String
        public var schema: JSONValue
        public var write: Bool
        /// Only adds things (never changes or hides what is there). MCP's destructiveHint is its opposite.
        public var additive = false
        /// Calling it twice with the same arguments has the same effect as calling it once.
        public var idempotent = false
        /// A short human-readable name for the tool, shown by MCP clients.
        public var title: String {
            let words = name.replacingOccurrences(of: "_", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }

    public struct Reply: Sendable {
        public var text: String
        public var isError = false
        public var image: Data?
        public var imageType: String?
    }

    public struct Failure: Error { public var message: String; init(_ m: String) { message = m } }

    // MARK: Tool list

    static func schema(_ props: [String: JSONValue], required: [String] = []) -> JSONValue {
        .object(["type": "object", "properties": .object(props), "required": .array(required.map { .string($0) })])
    }
    static func str(_ d: String) -> JSONValue { ["type": "string", "description": .string(d)] }
    static func bool(_ d: String) -> JSONValue { ["type": "boolean", "description": .string(d)] }
    static func int(_ d: String) -> JSONValue { ["type": "integer", "description": .string(d)] }
    static func strings(_ d: String) -> JSONValue { ["type": "array", "items": ["type": "string"], "description": .string(d)] }

    static let rangeProps: [String: JSONValue] = [
        "from": str("First local day, YYYY-MM-DD. Default: today."),
        "to": str("Last local day (inclusive), YYYY-MM-DD. Default: same as from."),
    ]
    static let writeProps: [String: JSONValue] = [
        "dry_run": bool("If true, nothing is saved; the reply shows the before/after diff."),
        "override_invoiced": bool("Entries marked invoiced are read-only unless this is true."),
    ]
    static func w(_ props: [String: JSONValue]) -> [String: JSONValue] { props.merging(writeProps) { a, _ in a } }
    static let entryID = str("Timesheet entry id, e.g. 2026-12-04_default_b (from list_entries).")
    private static let zoneProps: [String: JSONValue] = [
        "time_zone": str("IANA time zone that decides where each day starts and ends, e.g. America/New_York. Default: this Mac's current time zone, which is what the Worklog app shows. Pass the same zone on every call in a task: the same work falls on different days, and so in different entries, in different zones."),
    ]
    /// Adds the time_zone option to a tool that reads by day.
    private static func z(_ props: [String: JSONValue]) -> [String: JSONValue] { props.merging(zoneProps) { a, _ in a } }

    /// Every tool, with its MCP hints filled in.
    public static let tools: [Tool] = (coreTools + adminTools).map { t in
        var t = t
        t.additive = additiveTools.contains(t.name)
        t.idempotent = !t.write || idempotentTools.contains(t.name)
        return t
    }
    static let additiveTools: Set<String> = ["create_manual_entry", "record_payment", "create_project"]
    static let idempotentTools: Set<String> = [
        "set_customer_note", "update_entry", "set_current_project", "start_tracking", "stop_tracking",
        "set_invoiced", "update_settings", "update_project",
    ]

    static let coreTools: [Tool] = [
        Tool(name: "get_status", description: "Whether tracking is running or paused, the latest recorded activity, the current project and client, and this Mac's time zone (the zone days are grouped by when time_zone is not given).",
             schema: schema([:]), write: false),
        Tool(name: "list_clients", description: "Clients (the client names set on projects).", schema: schema([:]), write: false),
        Tool(name: "list_projects", description: "Projects with client, rate, archived flag, icon, repository folder, the keywords that point to each one, and paid (false for a personal project, which is tracked but never billed).", schema: schema([:]), write: false),
        Tool(name: "list_entries", description: "Timesheet entries (one per project per day) in a date range, with notes, totals and failed checks. Days are this Mac's local days unless time_zone is given.",
             schema: schema(z(rangeProps.merging([
                "client": str("Only this client name."), "project_id": str("Only this project."),
                "missing_note": bool("Only entries with no customer note."), "under_15_min": bool("Only entries shorter than 15 minutes."),
                "billable": bool("Only billable (true) or non-billable (false) entries."),
                "invoiced": bool("Only fully invoiced (true) or not fully invoiced (false) entries."),
             ]) { a, _ in a })), write: false),
        Tool(name: "get_entry", description: "One timesheet entry with its sessions, what was on screen (window titles with minutes), screenshot paths if screenshot access is enabled, and who last changed the customer note (source 'app' = typed by hand in Worklog, 'mcp' = written by an agent).",
             schema: schema(z(["entry_id": entryID]), required: ["entry_id"]), write: false),
        Tool(name: "list_segments", description: "Raw activity segments (runs of the same app and window) in a date range.",
             schema: schema(z(rangeProps.merging([
                "entry_id": str("Only segments of this entry."), "session_id": str("Only segments of this session."),
                "limit": int("Max rows, default 200."), "offset": int("Rows to skip, default 0."),
             ]) { a, _ in a })), write: false),
        Tool(name: "get_daily_summary", description: "Per day and client: exact and 6-minute-rounded totals, notes and issue count.",
             schema: schema(z(rangeProps)), write: false),
        Tool(name: "find_issues", description: "Entries failing a check: missing customer note, under 15 minutes, or an app/tool name in the customer note.",
             schema: schema(z(rangeProps)), write: false),
        Tool(name: "suggest_note", description: "Evidence for drafting a customer note for an entry (window titles, commit messages, earlier notes) plus a rough local draft. Nothing is saved; use set_customer_note to save.",
             schema: schema(z(["entry_id": entryID]), required: ["entry_id"]), write: false),
        Tool(name: "export", description: "Writes an export to disk and returns its path. type: 'timesheet' (CSV, one row per entry with the customer note), 'sessions' (CSV, one row per session), or 'everything' (folder of linked CSVs with README.md and schema.json). The PDF summary is only available in the app.",
             schema: schema(z(rangeProps.merging([
                "type": ["type": "string", "enum": ["timesheet", "sessions", "everything"]],
                "client": str("Only this client."), "project_id": str("Only this project."),
                "include_screenshots": bool("everything only: copy screenshot files into the export (needs screenshot access). Default false: paths only."),
                "redact": bool("everything only: replace window titles and URLs with [redacted]."),
                "zip": bool("everything only: zip the folder."),
                "output_dir": str("Folder to write into. Default: the Worklog data folder's exports/."),
             ]) { a, _ in a }), required: ["type"]), write: false),
        Tool(name: "get_screenshot", description: "Path of a screenshot (and optionally the image). Refused unless screenshot access is enabled in Worklog's Settings.",
             schema: schema(["screenshot_id": str("shot-YYYY-MM-DD-HHmm, from get_entry."), "include_image": bool("Also return the image as JPEG.")],
                            required: ["screenshot_id"]), write: false),
        Tool(name: "list_unassigned", description: "Time recorded before a project was chosen (\"no project yet\"). It is in no timesheet entry and no total until the user gives it a project in Worklog. Each stretch comes with the project its window titles point to, if any.",
             schema: schema(z(rangeProps)), write: false),
        Tool(name: "list_changes", description: "History of edits, newest first: when each was made, by whom (source 'app' = by hand in Worklog, 'mcp' = by an agent), with which tool, and every field's value before and after. Use it to see whether a note was written by hand before replacing it.",
             schema: schema(z([
                "entry_id": str("Only changes to this entry's notes."),
                "from": str("Only changes made on or after this local day, YYYY-MM-DD. Default: no limit."),
                "to": str("Only changes made up to and including this local day. Default: same as from."),
                "source": str("Only 'app' or 'mcp'."), "limit": int("Max rows, default 50."),
             ])), write: false),

        Tool(name: "set_customer_note", description: "Sets the customer-facing note on an entry (empty string clears it). Plain English, past tense, no app or tool names.",
             schema: schema(z(w(["entry_id": entryID, "note": str("The note.")])), required: ["entry_id", "note"]), write: true),
        Tool(name: "set_internal_note", description: "Sets the private note on an entry (never exported to the client). It replaces the note unless append is true.",
             schema: schema(z(w(["entry_id": entryID, "note": str("The note."),
                                 "append": bool("If true, the text is added as a new line under the existing private note instead of replacing it. A line that is already there is not added twice.")])),
                            required: ["entry_id", "note"]), write: true),
        Tool(name: "update_entry", description: "Changes an entry's project (or client, when that client has exactly one project), billable flag or invoiced flag. Applies to all its sessions; the notes move with it.",
             schema: schema(w(["entry_id": entryID, "project_id": str("New project."), "client": str("New client name."),
                               "billable": bool("Billable flag."), "invoiced": bool("Invoiced flag.")]), required: ["entry_id"]), write: true),
        Tool(name: "merge_entries", description: "Merges entries of the same day into the first one: their sessions take its project and billable flag, and the notes are joined.",
             schema: schema(w(["entry_ids": strings("Two or more entry ids; the first is kept.")]), required: ["entry_ids"]), write: true),
        Tool(name: "split_entry", description: "Splits an entry in two. Give session_ids to move, or a time 'at': sessions from then on move (a session spanning it is cut there). The original keeps its notes.",
             schema: schema(w(["entry_id": entryID, "session_ids": strings("Sessions to move to the new entry."),
                               "at": str("ISO 8601 time, or YYYY-MM-DD HH:mm local.")]), required: ["entry_id"]), write: true),
        Tool(name: "reassign_segments", description: "Moves whole sessions to another entry of the same day (to_entry_id) or to another project (project_id). To move part of a session, cut it first with split_entry and 'at'.",
             schema: schema(w(["session_ids": strings("Session ids, from get_entry."), "to_entry_id": str("Target entry."),
                               "project_id": str("Target project.")]), required: ["session_ids"]), write: true),
        Tool(name: "create_manual_entry", description: "Adds a manual session (time that was not tracked).",
             schema: schema(w(["start": str("ISO 8601 time, or YYYY-MM-DD HH:mm local."), "end": str("Same format."),
                               "project_id": str("Project. Default: the default project."), "title": str("Short title."),
                               "billable": bool("Default true."), "customer_note": str("Optional customer note for the entry it lands in.")]),
                            required: ["start", "end"]), write: true),
        Tool(name: "set_current_project", description: "Switches the project that new activity is recorded under. Give project_id, or client when that client has exactly one project.",
             schema: schema(["project_id": str("Project to switch to."), "client": str("Client name."), "dry_run": bool("Preview only.")]), write: true),
        Tool(name: "start_tracking", description: "Resumes recording (clears a pause). Turning the background recorder on for the first time must be done in the app.",
             schema: schema(["dry_run": bool("Preview only.")]), write: true),
        Tool(name: "stop_tracking", description: "Stops recording until start_tracking is called (an indefinite pause).",
             schema: schema(["dry_run": bool("Preview only.")]), write: true),
        Tool(name: "pause_tracking", description: "Pauses recording for a number of minutes.",
             schema: schema(["minutes": int("How long to pause."), "dry_run": bool("Preview only.")], required: ["minutes"]), write: true),
        Tool(name: "undo", description: "Reverts a change made through MCP: the given change_id, or the most recent one. Refused if the same fields were changed again since.",
             schema: schema(["change_id": str("From a write tool's reply. Default: latest MCP change."), "dry_run": bool("Preview only.")]), write: true),
    ]

    // MARK: Dispatch

    public static func call(_ name: String, _ args: JSONValue, calendar: Calendar = .current, now: Date = Date()) -> Reply {
        guard let tool = tools.first(where: { $0.name == name }) else { return Reply(text: "Unknown tool: \(name)", isError: true) }
        let settings = WorklogSettings.load()
        guard settings.mcpEnabled else {
            return Reply(text: "Agent access is turned off. Turn on \"Allow AI agents to connect\" in Worklog → Settings → Notes.", isError: true)
        }
        if tool.write, settings.mcpReadOnly {
            return Reply(text: "Worklog is in read-only mode for agents (Settings → Notes). \(name) was not run.", isError: true)
        }
        do {
            // time_zone moves the day boundary for this one call. Tools that change sessions don't take it:
            // sessions are cut at midnight in the Mac's own zone, and their edits are stored that way.
            var cal = calendar
            if let zone = args["time_zone"]?.stringValue, !zone.isEmpty {
                if tool.schema["properties"]?["time_zone"] != nil {
                    guard let asked = TimeZone(identifier: zone) else {
                        throw Failure("time_zone: '\(zone)' is not a known time zone. Use an IANA name such as America/New_York.")
                    }
                    cal.timeZone = asked
                } else if tool.write {
                    throw Failure("\(name) does not take time_zone: it changes sessions, which are cut at midnight in this Mac's own time zone. Call it without time_zone.")
                }
            }
            let ctx = Context(args: args, calendar: cal, now: now)
            if name == "get_screenshot" { return try ctx.getScreenshot() }
            return Reply(text: try ctx.run(name).text(pretty: true))
        } catch let f as Failure {
            return Reply(text: f.message, isError: true)
        } catch {
            return Reply(text: error.localizedDescription, isError: true)
        }
    }

    // MARK: Implementation

    struct Context {
        var args: JSONValue
        var calendar: Calendar
        var now: Date

        var tz: TimeZone { calendar.timeZone }
        func ts(_ d: Date) -> JSONValue { .string(Timestamp.format(d, tz: tz.secondsFromGMT(for: d))) }
        func string(_ key: String) -> String? { args[key]?.stringValue }
        func flag(_ key: String) -> Bool? { args[key]?.boolValue }
        func need(_ key: String) throws -> String {
            guard let s = string(key) else { throw Failure("Missing required argument: \(key)") }
            return s
        }

        func range() throws -> (from: Date, to: Date) {
            let today = Timesheet.day(now, calendar: calendar)
            let fromDay = string("from") ?? string("to") ?? today
            let toDay = string("to") ?? fromDay
            guard let from = SessionLoader.date(day: fromDay, calendar: calendar), let last = SessionLoader.date(day: toDay, calendar: calendar) else {
                throw Failure("Dates must be YYYY-MM-DD.")
            }
            guard last >= from else { throw Failure("'to' is before 'from'.") }
            guard let to = calendar.date(byAdding: .day, value: 1, to: last), to.timeIntervalSince(from) <= 400 * 86400 else {
                throw Failure("Range too long (max 400 days).")
            }
            return (from, to)
        }

        func time(_ key: String) throws -> Date {
            let s = try need(key)
            if let t = Timestamp.parse(s) { return t.date }
            for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz; f.dateFormat = format
                if let d = f.date(from: s) { return d }
            }
            throw Failure("\(key): could not read '\(s)'. Use 2026-12-04T14:30:00-05:00 or 2026-12-04 14:30.")
        }

        func dayEntries(_ day: String, _ state: WorklogState) throws -> [TimesheetEntry] {
            guard let from = SessionLoader.date(day: day, calendar: calendar), let to = calendar.date(byAdding: .day, value: 1, to: from) else {
                throw Failure("Bad date in id: \(day)")
            }
            return SessionLoader.entries(from: from, to: to, state: state, calendar: calendar)
        }

        func entry(_ id: String, _ state: WorklogState) throws -> TimesheetEntry {
            guard let key = EntryKey(id: id) else { throw Failure("'\(id)' is not an entry id. Ids look like 2026-12-04_default_b.") }
            guard let e = try dayEntries(key.day, state).first(where: { $0.id == id }) else {
                throw Failure("No entry '\(id)'. Use list_entries to see the entries for that day.")
            }
            return e
        }

        func guardInvoiced(_ e: TimesheetEntry) throws {
            if e.invoiced != .no, flag("override_invoiced") != true {
                throw Failure("Entry \(e.id) is marked invoiced and is read-only. Pass override_invoiced: true to change it anyway.")
            }
        }

        func json(_ e: TimesheetEntry, _ settings: WorklogSettings) -> JSONValue {
            let p = settings.project(e.projectID)
            var out: [String: JSONValue] = [
                "entry_id": .string(e.id), "date": .string(e.day), "client": .string(p?.client ?? ""),
                "project_id": .string(e.projectID), "project": .string(p?.name ?? ""),
                "start": ts(e.start), "end": ts(e.end), "duration_seconds": .number(e.seconds.rounded()),
                "hours": .number((e.seconds / 36).rounded() / 100), "rounded_hours_6min": .number(e.roundedSeconds6 / 3600),
                "billable": .bool(e.billable), "invoiced": .string(e.invoiced.rawValue), "session_count": .number(Double(e.sessions.count)),
                "customer_note": .string(e.customerNote), "internal_note": .string(e.internalNote),
                "issues": .array(e.checks.map { .string($0.rawValue) }),
                "tool_names_in_note": .array(e.toolNames.map { .string($0) }),
            ]
            // The same names as the Export Everything columns (entries.csv).
            out["local_date"] = .string(e.day)
            out["check_missing_note"] = .bool(e.checks.contains(.missingNote))
            out["check_under_15_min"] = .bool(e.checks.contains(.under15Minutes))
            out["check_tool_name_in_note"] = .bool(e.checks.contains(.toolNameInNote))
            return .object(out)
        }

        func json(_ s: WorkSession) -> JSONValue {
            .object(["session_id": .string(s.id), "start": ts(s.start), "end": ts(s.end), "duration_seconds": .number(s.duration.rounded()),
                     "title": .string(s.title), "kind": .string(s.isManual ? "manual" : "automatic"), "invoiced": .bool(s.invoiced)])
        }

        func json(_ c: FieldChange) -> JSONValue {
            .object(["file": .string(c.file.rawValue), "field": .string(c.path.joined(separator: ".")),
                     "before": c.before ?? .null, "after": c.after ?? .null])
        }

        // MARK: Read tools

        func run(_ name: String) throws -> JSONValue {
            switch name {
            case "get_status": return status()
            case "list_clients": return listClients()
            case "list_projects": return listProjects()
            case "list_entries": return try listEntries()
            case "get_entry": return try getEntry()
            case "list_segments": return try listSegments()
            case "get_daily_summary": return try dailySummary()
            case "find_issues": return try findIssues()
            case "suggest_note": return try suggestNote()
            case "export": return try export()
            case "list_changes": return try listChanges()
            case "list_unassigned": return try listUnassigned()
            case "set_current_project": return try setCurrentProject()
            case "set_customer_note": return try setNote(customer: true)
            case "set_internal_note": return try setNote(customer: false)
            case "update_entry": return try updateEntry()
            case "merge_entries": return try mergeEntries()
            case "split_entry": return try splitEntry()
            case "reassign_segments": return try reassign()
            case "create_manual_entry": return try createManual()
            case "start_tracking", "stop_tracking", "pause_tracking": return try tracking(name)
            case "undo": return try undo()
            case "set_invoiced": return try setInvoiced()
            case "list_payments": return try listPayments()
            case "record_payment": return try recordPayment()
            case "get_settings": return getSettings()
            case "update_settings": return try updateSettings()
            case "create_project": return try createProject()
            case "update_project": return try updateProject()
            default: throw Failure("Unknown tool: \(name)")
            }
        }

        func status() -> JSONValue {
            let state = WorklogState.load()
            let s = state.settings
            let last = LogReader.read(day: Timesheet.day(now, calendar: calendar)).last
            let recent = last.map { now.timeIntervalSince($0.t) < 180 } ?? false
            let paused = s.isPaused(at: now)
            let p = s.project(s.currentProjectID) ?? (s.currentProjectID == Project.offID ? Project.off : nil)
            var out: [String: JSONValue] = [
                "tracking": .string(paused ? "paused" : (recent ? "recording" : "not_recording")),
                "paused": .bool(paused), "paused_until": s.pausedUntil.map(ts) ?? .null,
                "paused_indefinitely": .bool(s.pausedIndefinitely),
                "current_project_id": .string(s.currentProjectID), "current_project": .string(p?.name ?? ""),
                "current_client": .string(p?.client ?? ""),
                "agent_read_only": .bool(s.mcpReadOnly), "agent_screenshot_access": .bool(s.mcpScreenshots),
                "time_zone": .string(tz.identifier),
                // True while new activity is held as "no job yet" because the user hasn't said which job it is.
                "awaiting_job": .bool(s.currentProjectID == Project.unassignedID),
                // True while the user has said they are not working on any project: that time is counted nowhere.
                "not_working": .bool(s.currentProjectID == Project.offID),
            ]
            if !paused, !recent {
                out["note"] = "No sample in the last 3 minutes: the screen may be locked, or Worklog isn't open (it records only while it is open)."
            }
            if let last {
                out["last_sample"] = .object([
                    "time": .string(Timestamp.format(last.t, tz: last.tz)), "app": .string(last.displayApp),
                    "window_title": .string(last.win ?? ""), "active": .bool(last.isActive), "idle_seconds": .number(Double(last.idle)),
                ])
            }
            return .object(out)
        }

        func listClients() -> JSONValue {
            let projects = WorklogSettings.load().projects
            var names: [String] = []
            for p in projects where !names.contains(p.client) { names.append(p.client) }
            return .array(names.map { n in
                .object(["client_id": .string(FullExport.clientID(n)), "name": .string(n),
                         "project_ids": .array(projects.filter { $0.client == n }.map { .string($0.id) })])
            })
        }

        func listProjects() -> JSONValue {
            let s = WorklogSettings.load()
            return .array(s.projects.map { p in
                .object(["project_id": .string(p.id), "name": .string(p.name), "client": .string(p.client),
                         "rate": .number(s.rate(for: p.id)), "currency": .string(s.currency), "archived": .bool(p.archived),
                         "is_default": .bool(p.id == s.defaultProjectID), "is_current": .bool(p.id == s.currentProjectID),
                         "icon": .string(p.icon ?? ""), "repo_path": .string(p.repoPath ?? ""), "paid": .bool(p.paid),
                         "keywords": .array(p.keywords.map { JSONValue.string($0) })])
            })
        }

        func filteredEntries(_ state: WorklogState) throws -> [TimesheetEntry] {
            let r = try range()
            return SessionLoader.entries(from: r.from, to: r.to, state: state, calendar: calendar).filter { e in
                if let c = string("client"), state.settings.project(e.projectID)?.client != c { return false }
                if let p = string("project_id"), e.projectID != p { return false }
                if flag("missing_note") == true, !e.checks.contains(.missingNote) { return false }
                if flag("under_15_min") == true, !e.checks.contains(.under15Minutes) { return false }
                if let b = flag("billable"), e.billable != b { return false }
                if let i = flag("invoiced"), (e.invoiced == .yes) != i { return false }
                return true
            }
        }

        func listEntries() throws -> JSONValue {
            let state = WorklogState.load()
            let list = try filteredEntries(state)
            return .object(["count": .number(Double(list.count)), "time_zone": .string(tz.identifier),
                            "entries": .array(list.map { json($0, state.settings) })])
        }

        func getEntry() throws -> JSONValue {
            let state = WorklogState.load()
            let e = try entry(try need("entry_id"), state)
            guard case .object(var out) = json(e, state.settings) else { return .null }
            out["sessions"] = .array(e.sessions.map(json))
            out["time_zone"] = .string(tz.identifier)
            out["customer_note_last_change"] = lastNoteChange(e.id, field: "customerNote")
            var onScreen: [String: Int] = [:]
            var shots: [JSONValue] = []
            for s in e.sessions {
                for sample in s.samples {
                    if sample.isActive { onScreen[sample.displayApp + (sample.win.map { " — " + $0 } ?? ""), default: 0] += 1 }
                    if let shot = sample.shot {
                        let url = Paths.screenshot(day: sample.day, name: shot)
                        shots.append(.object([
                            "screenshot_id": .string("shot-\(sample.day)-\((shot as NSString).deletingPathExtension)"),
                            "captured_at": .string(Timestamp.format(sample.t, tz: sample.tz)), "path": .string(url.path),
                            "file_exists": .bool(FileManager.default.fileExists(atPath: url.path)),
                        ]))
                    }
                }
            }
            out["on_screen"] = .array(onScreen.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(40).map {
                .object(["app_and_window": .string($0.key), "minutes": .number(Double($0.value))])
            })
            if state.settings.mcpScreenshots {
                out["screenshots"] = .array(shots)
            } else {
                out["screenshots"] = .string("\(shots.count) screenshot(s); screenshot access is off in Worklog's Settings.")
            }
            return .object(out)
        }

        func listSegments() throws -> JSONValue {
            let state = WorklogState.load()
            var r = try range()
            if string("from") == nil, let id = string("entry_id"), let key = EntryKey(id: id),
               let d = SessionLoader.date(day: key.day, calendar: calendar), let next = calendar.date(byAdding: .day, value: 1, to: d) {
                r = (d, next)
            }
            let sessions = SessionLoader.sessions(from: r.from, to: r.to, settings: state.settings, entries: state.entries, calendar: calendar)
            var sessionOf: [Int: WorkSession] = [:]
            for s in sessions { for sample in s.samples { sessionOf[Int(sample.t.timeIntervalSince1970)] = s } }
            // A log file is named for the day in the zone the Mac was in when it was recorded, which can be
            // the day before or after in the zone asked for: read a day either side, then keep the range.
            var samples: [Sample] = []
            var day = calendar.date(byAdding: .day, value: -1, to: r.from) ?? r.from
            let lastDay = calendar.date(byAdding: .day, value: 1, to: r.to) ?? r.to
            while day <= lastDay {
                samples += LogReader.read(day: Timesheet.day(day, calendar: calendar))
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
            samples = samples.filter { $0.t >= r.from && $0.t < r.to }.sorted { $0.t < $1.t }
            var segments = SegmentBuilder.build(samples: samples) { sessionOf[Int($0.t.timeIntervalSince1970)]?.id }
            if let sid = string("session_id") { segments = segments.filter { $0.sessionID == sid } }
            if let eid = string("entry_id") {
                segments = segments.filter { seg in
                    sessionOf[Int(seg.first.t.timeIntervalSince1970)].map { $0.counted && Timesheet.key(for: $0, store: state.timesheet, calendar: calendar).id == eid } ?? false
                }
            }
            let offset = max(0, args["offset"]?.intValue ?? 0), limit = min(2000, max(1, args["limit"]?.intValue ?? 200))
            let page = segments.dropFirst(offset).prefix(limit)
            return .object([
                "total": .number(Double(segments.count)), "offset": .number(Double(offset)),
                "time_zone": .string(tz.identifier),
                "segments": .array(page.map { seg in
                    let session = sessionOf[Int(seg.first.t.timeIntervalSince1970)]
                    return .object([
                        "segment_id": .string(seg.id), "session_id": seg.sessionID.map { .string($0) } ?? .null,
                        "entry_id": session.flatMap { $0.counted ? .string(Timesheet.key(for: $0, store: state.timesheet, calendar: calendar).id) : nil } ?? .null,
                        "start": .string(Timestamp.format(seg.start, tz: seg.first.tz)), "end": .string(Timestamp.format(seg.end, tz: seg.first.tz)),
                        "duration_seconds": .number(seg.seconds), "state": .string(seg.isActive ? "active" : "idle"),
                        "app": .string(seg.first.displayApp), "bundle_id": .string(seg.first.app ?? ""),
                        "window_title": .string(seg.first.win ?? ""), "url": .string(seg.first.url ?? ""),
                    ])
                }),
            ])
        }

        func dailySummary() throws -> JSONValue {
            let state = WorklogState.load()
            let r = try range()
            let list = SessionLoader.entries(from: r.from, to: r.to, state: state, calendar: calendar)
            var groups: [String: [TimesheetEntry]] = [:]
            for e in list { groups[e.day + "\u{1}" + (state.settings.project(e.projectID)?.client ?? ""), default: []].append(e) }
            return .array(groups.keys.sorted().map { key in
                let es = groups[key] ?? []
                let parts = key.components(separatedBy: "\u{1}")
                let total = es.reduce(0) { $0 + $1.seconds }, billable = es.filter(\.billable).reduce(0) { $0 + $1.seconds }
                return .object([
                    "date": .string(parts[0]), "client": .string(parts[1]), "entry_count": .number(Double(es.count)),
                    "duration_seconds": .number(total.rounded()), "hours": .number((total / 36).rounded() / 100),
                    "rounded_hours_6min": .number(ReportMath.round(total, toMinutes: 6) / 3600),
                    "billable_rounded_hours_6min": .number(ReportMath.round(billable, toMinutes: 6) / 3600),
                    "customer_notes": .array(es.map(\.customerNote).filter { !$0.isEmpty }.map { .string($0) }),
                    "internal_notes": .array(es.map(\.internalNote).filter { !$0.isEmpty }.map { .string($0) }),
                    "issue_count": .number(Double(es.reduce(0) { $0 + $1.checks.count })),
                ])
            })
        }

        func findIssues() throws -> JSONValue {
            let state = WorklogState.load()
            let r = try range()
            var out: [JSONValue] = []
            for e in SessionLoader.entries(from: r.from, to: r.to, state: state, calendar: calendar) {
                for check in e.checks {
                    let detail: String = switch check {
                    case .missingNote: "No customer note."
                    case .under15Minutes: "Only \(Int((e.seconds / 60).rounded())) minutes."
                    case .toolNameInNote: "Customer note mentions: " + e.toolNames.joined(separator: ", ")
                    }
                    out.append(.object(["entry_id": .string(e.id), "date": .string(e.day),
                                        "project": .string(state.settings.project(e.projectID)?.name ?? ""),
                                        "issue": .string(check.rawValue), "detail": .string(detail)]))
                }
            }
            return .object(["count": .number(Double(out.count)), "time_zone": .string(tz.identifier), "issues": .array(out)])
        }

        func suggestNote() throws -> JSONValue {
            let state = WorklogState.load()
            let e = try entry(try need("entry_id"), state)
            let ev = NoteSuggester.evidence(for: e, state: state)
            return .object([
                "entry_id": .string(e.id), "current_customer_note": .string(e.customerNote),
                "local_draft": .string(NoteSuggester.localDraft(ev, settings: state.settings)),
                "guidance": .string(NoteSuggester.instructions),
                "evidence": .object([
                    "activities": .array(ev.activities.map { .object(["subject": .string($0.subject), "minutes": .number(Double($0.minutes))]) }),
                    "websites": .array(ev.hosts.map { .string($0) }),
                    "commit_messages": .array(ev.commits.map { .string($0) }),
                    "earlier_notes_for_project": .array(ev.earlierNotes.map { .string($0) }),
                ]),
                "saved": false,
            ])
        }

        func export() throws -> JSONValue {
            let state = WorklogState.load()
            let r = try range()
            let type = try need("type")
            let parent = string("output_dir").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) } ?? Paths.exports
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let last = calendar.date(byAdding: .day, value: -1, to: r.to) ?? r.to
            let span = "\(Timesheet.day(r.from, calendar: calendar)) to \(Timesheet.day(last, calendar: calendar))"
            func projectOK(_ id: String) -> Bool {
                if let p = string("project_id"), id != p { return false }
                if let c = string("client"), state.settings.project(id)?.client != c { return false }
                return true
            }
            switch type {
            case "timesheet":
                let entries = SessionLoader.entries(from: r.from, to: r.to, state: state, calendar: calendar).filter { projectOK($0.projectID) }
                let url = parent.appendingPathComponent("Timesheet \(span).csv")
                try Data(SimpleCSV.timesheet(entries, settings: state.settings, calendar: calendar).utf8).write(to: url, options: .atomic)
                return .object(["path": .string(url.path), "rows": .number(Double(entries.count)),
                                "entries_with_issues": .number(Double(entries.filter { !$0.checks.isEmpty }.count))])
            case "sessions":
                let sessions = SessionLoader.sessions(from: r.from, to: r.to, settings: state.settings, entries: state.entries, calendar: calendar)
                    .filter { $0.counted && projectOK($0.projectID) }
                let url = parent.appendingPathComponent("Worklog \(span).csv")
                try Data(SimpleCSV.sessions(sessions, settings: state.settings, calendar: calendar).utf8).write(to: url, options: .atomic)
                return .object(["path": .string(url.path), "rows": .number(Double(sessions.count))])
            case "everything":
                var o = FullExport.Options(from: r.from, to: r.to)
                o.projectIDs = string("project_id").map { [$0] }
                o.clients = string("client").map { [$0] }
                o.redact = flag("redact") ?? false
                o.zip = flag("zip") ?? false
                if flag("include_screenshots") == true {
                    guard state.settings.mcpScreenshots else { throw Failure("include_screenshots needs screenshot access, which is off in Worklog's Settings.") }
                    o.copyScreenshots = true
                }
                let result = try FullExport.run(options: o, into: parent, state: state, calendar: calendar, now: now)
                return .object(["path": .string(result.url.path),
                                "rows": .object(result.rowCounts.mapValues { .number(Double($0)) })])
            default:
                throw Failure("type must be timesheet, sessions or everything.")
            }
        }

        func getScreenshot() throws -> Reply {
            guard WorklogSettings.load().mcpScreenshots else {
                throw Failure("Screenshot access is off. It can be turned on in Worklog → Settings → Notes.")
            }
            let id = try need("screenshot_id")
            let parts = id.split(separator: "-").map(String.init)
            guard parts.count == 5, parts[0] == "shot", parts[4].allSatisfy(\.isNumber) else { throw Failure("screenshot_id looks like shot-2026-12-04-1420.") }
            let day = parts[1...3].joined(separator: "-")
            guard SessionLoader.date(day: day, calendar: calendar) != nil else { throw Failure("Bad date in screenshot_id.") }
            let url = Paths.screenshot(day: day, name: parts[4] + ".heic")
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw Failure("That screenshot is no longer on disk (screenshots are removed after the retention period).")
            }
            var reply = Reply(text: JSONValue.object(["screenshot_id": .string(id), "path": .string(url.path)]).text(pretty: true))
            if flag("include_image") == true, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                let data = NSMutableData()
                if let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) {
                    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
                    if CGImageDestinationFinalize(dest) { reply.image = data as Data; reply.imageType = "image/jpeg" }
                }
            }
            return reply
        }

        // MARK: Jobs

        func listUnassigned() throws -> JSONValue {
            let state = WorklogState.load()
            let r = try range()
            let waiting = SessionLoader.sessions(from: r.from, to: r.to, settings: state.settings, entries: state.entries, calendar: calendar)
                .filter { $0.unassigned && !$0.deleted && !$0.notWork }
            var rows: [JSONValue] = []
            var total: TimeInterval = 0
            for session in waiting {
                total += session.duration
                var row: [String: JSONValue] = [
                    "session_id": .string(session.id), "date": .string(Timesheet.day(session.start, calendar: calendar)),
                    "start": ts(session.start), "end": ts(session.end), "duration_seconds": .number(session.duration.rounded()),
                    "title": .string(session.title),
                ]
                if let guess = ProjectMatcher.suggest(samples: session.samples, projects: state.settings.projects) {
                    row["suggested_project_id"] = .string(guess.projectID)
                    row["suggested_project"] = .string(state.settings.project(guess.projectID)?.name ?? "")
                } else {
                    row["suggested_project_id"] = JSONValue.null
                }
                rows.append(.object(row))
            }
            return .object(["count": .number(Double(rows.count)), "duration_seconds": .number(total.rounded()),
                            "time_zone": .string(tz.identifier), "sessions": .array(rows)])
        }

        func setCurrentProject() throws -> JSONValue {
            return try write("set_current_project") { state in
                guard let id = try resolveProject(state) else { throw Failure("Give project_id or client.") }
                guard state.settings.project(id)?.archived == false else { throw Failure("Project '\(id)' is archived.") }
                state.settings.currentProjectID = id
                state.settings.lastJobID = id
                state.settings.projectChosenAt = now
                let p = state.settings.project(id)
                return ["current_project_id": .string(id), "current_project": .string(p?.name ?? ""), "current_client": .string(p?.client ?? "")]
            }
        }

        // MARK: Change history

        /// The newest logged change to one of an entry's notes; null when it has not changed since
        /// change logging was added.
        func lastNoteChange(_ id: String, field: String) -> JSONValue {
            for r in ChangeLog.readAll().reversed() {
                if r.changes.contains(where: { $0.file == .timesheet && $0.path == ["notes", id, field] }) {
                    return .object(["change_id": .string(r.id), "time": ts(r.time), "source": .string(r.source), "tool": .string(r.tool)])
                }
            }
            return .null
        }

        func listChanges() throws -> JSONValue {
            var records = ChangeLog.readAll()   // in the order they were made
            if let id = string("entry_id") {
                guard EntryKey(id: id) != nil else { throw Failure("'\(id)' is not an entry id. Ids look like 2026-12-04_default_b.") }
                records = records.filter { record in
                    record.changes.contains(where: { $0.file == .timesheet && $0.path.count > 1 && $0.path[0] == "notes" && $0.path[1] == id })
                }
            }
            if let source = string("source") { records = records.filter { $0.source == source } }
            if string("from") != nil || string("to") != nil {
                let r = try range()
                records = records.filter { $0.time >= r.from && $0.time < r.to }
            }
            let limit = min(500, max(1, args["limit"]?.intValue ?? 50))
            let newestFirst = Array(records.reversed())
            let page: [JSONValue] = newestFirst.prefix(limit).map { record in
                JSONValue.object([
                    "change_id": .string(record.id), "time": ts(record.time), "source": .string(record.source),
                    "tool": .string(record.tool), "reverts": record.reverts.map { JSONValue.string($0) } ?? JSONValue.null,
                    "changes": .array(record.changes.map(json)),
                ])
            }
            return .object(["total": .number(Double(newestFirst.count)), "time_zone": .string(tz.identifier), "changes": .array(page)])
        }

        // MARK: Write tools

        /// Runs a change inside a locked transaction and reports the diff.
        func write(_ tool: String, _ body: (inout WorklogState) throws -> [String: JSONValue]) throws -> JSONValue {
            let dry = flag("dry_run") ?? false
            var extra: [String: JSONValue] = [:]
            var logged = args
            if case .object(var o) = logged { o["dry_run"] = nil; logged = .object(o) }
            let outcome = try Store.transact(source: "mcp", tool: tool, arguments: logged, dryRun: dry) { state in
                guard state.settings.mcpEnabled, !state.settings.mcpReadOnly else { throw Failure("Agent writes are not allowed right now (check Worklog's Settings).") }
                extra = try body(&state)
            }
            var out: [String: JSONValue] = [
                "dry_run": .bool(dry), "saved": .bool(outcome.record != nil),
                "changes": .array(outcome.changes.map(json)),
            ]
            if let id = outcome.record?.id { out["change_id"] = .string(id); out["undo"] = .string("Call undo with change_id \(id) to revert.") }
            if outcome.changes.isEmpty { out["message"] = "Nothing to change." }
            else if dry { out["message"] = "Dry run: nothing was saved. Call again without dry_run to apply." }
            return .object(out.merging(extra) { a, _ in a })
        }

        func after(_ day: String, _ state: WorklogState) throws -> JSONValue {
            .array(try dayEntries(day, state).map { json($0, state.settings) })
        }

        func setNote(customer: Bool) throws -> JSONValue {
            let id = try need("entry_id"), note = try need("note").trimmingCharacters(in: .whitespacesAndNewlines)
            let append = !customer && flag("append") == true
            return try write(customer ? "set_customer_note" : "set_internal_note") { state in
                let e = try entry(id, state)
                try guardInvoiced(e)
                // append: add a line under the private note that is there; a line already there is not added again.
                let old = e.internalNote
                let unchanged = note.isEmpty || old.components(separatedBy: "\n").contains(note)
                let text = append && !old.isEmpty ? (unchanged ? old : old + "\n" + note) : note
                state.timesheet.setNote(id) { if customer { $0.customerNote = text } else { $0.internalNote = text } }
                var extra: [String: JSONValue] = ["entry": json(try entry(id, state), state.settings)]
                if customer {
                    let names = ToolNames.find(in: note, extra: Set(e.sessions.flatMap { $0.samples.compactMap(\.appName) }),
                                               ignoring: ToolNames.exceptions(state.settings))
                    if !names.isEmpty { extra["warning"] = .string("The note mentions app or tool names: " + names.joined(separator: ", ")) }
                }
                return extra
            }
        }

        private func join(_ a: String?, _ b: String?) -> String? {
            let parts = [a, b].compactMap { $0 }.filter { !$0.isEmpty }
            return parts.isEmpty ? nil : (parts.count == 2 && parts[0] == parts[1] ? parts[0] : parts.joined(separator: " "))
        }

        private func moveNote(from old: String, to new: String, _ ts: inout TimesheetStore) {
            guard old != new, let n = ts.notes[old] else { return }
            ts.notes[old] = nil
            ts.setNote(new) { $0.customerNote = join($0.customerNote, n.customerNote); $0.internalNote = join($0.internalNote, n.internalNote) }
        }

        func resolveProject(_ state: WorklogState) throws -> String? {
            if let id = string("project_id") {
                guard state.settings.project(id) != nil else { throw Failure("No project '\(id)'. Use list_projects.") }
                return id
            }
            if let client = string("client") {
                let matches = state.settings.activeProjects.filter { $0.client == client }
                guard matches.count == 1 else {
                    throw Failure(matches.isEmpty ? "No active project has client '\(client)'." : "Client '\(client)' has \(matches.count) projects; pass project_id.")
                }
                return matches[0].id
            }
            return nil
        }

        func updateEntry() throws -> JSONValue {
            let id = try need("entry_id")
            return try write("update_entry") { state in
                let e = try entry(id, state)
                try guardInvoiced(e)
                var key = e.key
                if let p = try resolveProject(state) { for s in e.sessions { state.entries.setProject(s, p) }; key.projectID = p }
                if let b = flag("billable") { for s in e.sessions { state.entries.setBillable(s, b) }; key.billable = b }
                if let i = flag("invoiced") { for s in e.sessions { state.entries.setInvoiced(s, i) } }
                moveNote(from: id, to: key.id, &state.timesheet)
                return ["entry_id_after": .string(key.id), "entries_after": try after(key.day, state)]
            }
        }

        func mergeEntries() throws -> JSONValue {
            guard let ids = args["entry_ids"]?.arrayValue?.compactMap(\.stringValue), ids.count >= 2, Set(ids).count == ids.count else {
                throw Failure("entry_ids needs two or more different entry ids.")
            }
            return try write("merge_entries") { state in
                let list = try ids.map { try entry($0, state) }
                let target = list[0]
                guard list.allSatisfy({ $0.day == target.day }) else { throw Failure("Entries must be on the same day to merge.") }
                for e in list { try guardInvoiced(e) }
                for e in list.dropFirst() {
                    for s in e.sessions {
                        if s.projectID != target.projectID { state.entries.setProject(s, target.projectID) }
                        if s.billable != target.billable { state.entries.setBillable(s, target.billable) }
                        state.timesheet.groups[s.id] = target.key.group
                    }
                    moveNote(from: e.id, to: target.id, &state.timesheet)
                }
                return ["entry_id_after": .string(target.id), "entries_after": try after(target.day, state)]
            }
        }

        private func newGroup(_ day: String, _ state: WorklogState) throws -> String {
            let used = try dayEntries(day, state).compactMap { $0.key.group.flatMap { Int($0) } }
            return String((used.max() ?? 1) + 1)
        }

        func splitEntry() throws -> JSONValue {
            let id = try need("entry_id")
            let at = string("at") != nil ? try time("at") : nil
            let listed = args["session_ids"]?.arrayValue?.compactMap(\.stringValue)
            guard (at != nil) != (listed != nil) else { throw Failure("Give either session_ids or at.") }
            return try write("split_entry") { state in
                let e = try entry(id, state)
                try guardInvoiced(e)
                var moving: [String]
                if let at {
                    let cut = Date(timeIntervalSince1970: at.timeIntervalSince1970.rounded())
                    moving = e.sessions.filter { $0.start >= cut }.map(\.id)
                    if let s = e.sessions.first(where: { !$0.isManual && $0.start < cut && $0.end > cut }) {
                        if !state.entries.splits.contains(cut) { state.entries.splits.append(cut) }
                        if let end = state.entries.edit(for: s.anchor)?.end {
                            state.entries.update(s.anchor) { $0.end = nil }
                            state.entries.update(cut) { $0.end = end }
                        }
                        // The new piece inherits the first half's edits that define the entry.
                        if let edit = state.entries.edit(for: s.anchor) {
                            state.entries.update(cut) { $0.projectID = edit.projectID; $0.billable = edit.billable; $0.invoiced = edit.invoiced }
                        }
                        moving.append("a-" + Entries.key(cut))
                    } else if e.sessions.contains(where: { $0.isManual && $0.start < cut && $0.end > cut }) {
                        throw Failure("That time is inside a manual entry, which can't be cut. Pass session_ids instead.")
                    }
                    guard !moving.isEmpty, e.start < cut else { throw Failure("Nothing to split: 'at' must fall inside the entry (\(ts(e.start).stringValue ?? "") to \(ts(e.end).stringValue ?? "")).") }
                } else {
                    moving = listed ?? []
                    let known = Set(e.sessions.map(\.id))
                    guard !moving.isEmpty, moving.allSatisfy(known.contains) else { throw Failure("session_ids must be sessions of this entry (see get_entry).") }
                    guard moving.count < e.sessions.count else { throw Failure("At least one session must stay in the original entry.") }
                }
                let group = try newGroup(e.day, state)
                for sid in moving { state.timesheet.groups[sid] = group }
                var key = e.key
                key.group = group
                return ["new_entry_id": .string(key.id), "entries_after": try after(e.day, state)]
            }
        }

        func reassign() throws -> JSONValue {
            guard let ids = args["session_ids"]?.arrayValue?.compactMap(\.stringValue), !ids.isEmpty else { throw Failure("session_ids is required.") }
            let targetID = string("to_entry_id")
            guard (targetID != nil) != (string("project_id") != nil) else { throw Failure("Give either to_entry_id or project_id.") }
            return try write("reassign_segments") { state in
                var days = Set<String>()
                for sid in ids {
                    let epoch: Double? = sid.hasPrefix("a-") ? Double(sid.dropFirst(2)) : state.entries.manual.first { "m-" + $0.id == sid }?.start.timeIntervalSince1970
                    guard let epoch else { throw Failure("No session '\(sid)'.") }
                    days.insert(Timesheet.day(Date(timeIntervalSince1970: epoch), calendar: calendar))
                }
                guard days.count == 1, let day = days.first else { throw Failure("Sessions must all be on the same day.") }
                let entries = try dayEntries(day, state)
                let target = try targetID.map { try entry($0, state) }
                if let target {
                    guard target.day == day else { throw Failure("The target entry is on a different day.") }
                    try guardInvoiced(target)
                }
                let project = try target?.projectID ?? resolveProject(state)!
                for sid in ids {
                    guard let source = entries.first(where: { $0.sessions.contains { $0.id == sid } }),
                          let s = source.sessions.first(where: { $0.id == sid }) else {
                        throw Failure("Session '\(sid)' is not part of a timesheet entry on \(day) (deleted or not-work sessions can't be moved).")
                    }
                    try guardInvoiced(source)
                    if s.projectID != project { state.entries.setProject(s, project) }
                    if let target, s.billable != target.billable { state.entries.setBillable(s, target.billable) }
                    state.timesheet.groups[sid] = target?.key.group
                }
                return ["entries_after": try after(day, state)]
            }
        }

        func createManual() throws -> JSONValue {
            let start = try time("start"), end = try time("end")
            guard end > start, end.timeIntervalSince(start) <= 24 * 3600 else { throw Failure("end must be after start, and within 24 hours of it.") }
            return try write("create_manual_entry") { state in
                let project = try resolveProject(state) ?? state.settings.defaultProjectID
                let m = ManualEntry(start: start, end: end, title: string("title") ?? "Manual entry", projectID: project, billable: flag("billable") ?? true)
                state.entries.manual.append(m)
                let key = EntryKey(day: Timesheet.day(start, calendar: calendar), projectID: project, billable: m.billable)
                if let note = string("customer_note"), !note.isEmpty {
                    if let existing = try dayEntries(key.day, state).first(where: { $0.id == key.id }) { try guardInvoiced(existing) }
                    state.timesheet.setNote(key.id) { $0.customerNote = join($0.customerNote, note) }
                }
                return ["session_id": .string("m-" + m.id), "entry_id": .string(key.id), "entries_after": try after(key.day, state)]
            }
        }

        func tracking(_ name: String) throws -> JSONValue {
            let minutes = args["minutes"]?.intValue
            if name == "pause_tracking" { guard let minutes, minutes > 0, minutes <= 7 * 24 * 60 else { throw Failure("minutes must be between 1 and 10080.") } }
            return try write(name) { state in
                switch name {
                case "start_tracking": state.settings.pausedUntil = nil; state.settings.pausedIndefinitely = false
                case "stop_tracking": state.settings.pausedUntil = nil; state.settings.pausedIndefinitely = true
                default:
                    state.settings.pausedUntil = Date(timeIntervalSince1970: (now.timeIntervalSince1970 + Double(minutes ?? 0) * 60).rounded())
                    state.settings.pausedIndefinitely = false
                }
                return ["paused": .bool(state.settings.isPaused(at: now))]
            }
        }

        func undo() throws -> JSONValue {
            let records = ChangeLog.readAll()
            let reverted = Set(records.compactMap(\.reverts))
            let target: ChangeRecord
            if let id = string("change_id") {
                guard let r = records.first(where: { $0.id == id }) else { throw Failure("No change '\(id)'.") }
                guard r.source == "mcp" else { throw Failure("Only changes made through MCP can be undone here.") }
                guard r.reverts == nil else { throw Failure("'\(id)' is itself an undo. Re-apply the original change instead.") }
                guard !reverted.contains(id) else { throw Failure("'\(id)' was already undone.") }
                target = r
            } else {
                guard let r = records.last(where: { $0.source == "mcp" && $0.reverts == nil && !reverted.contains($0.id) }) else {
                    throw Failure("There is no MCP change to undo.")
                }
                target = r
            }
            let dry = flag("dry_run") ?? false
            let outcome = try Store.transact(source: "mcp", tool: "undo", arguments: ["change_id": .string(target.id)], dryRun: dry, reverts: target.id) { state in
                guard state.settings.mcpEnabled, !state.settings.mcpReadOnly else { throw Failure("Agent writes are not allowed right now.") }
                for file in DataFile.allCases {
                    let changes = target.changes.filter { $0.file == file }
                    guard !changes.isEmpty else { continue }
                    let tree = state.tree(file)
                    for c in changes where JSONDiff.value(at: c.path, in: tree) != c.after {
                        throw Failure("Can't undo \(target.id): \(file.rawValue).\(c.path.joined(separator: ".")) was changed again afterwards. Nothing was reverted.")
                    }
                    guard state.setTree(JSONDiff.apply(changes, to: tree, reverse: true), for: file) else {
                        throw Failure("Can't undo \(target.id): the earlier state is no longer valid.")
                    }
                }
            }
            return .object([
                "dry_run": .bool(dry), "saved": .bool(outcome.record != nil), "reverted_change_id": .string(target.id),
                "reverted_tool": .string(target.tool), "changes": .array(outcome.changes.map(json)),
                "change_id": outcome.record.map { .string($0.id) } ?? .null,
            ])
        }
    }
}
