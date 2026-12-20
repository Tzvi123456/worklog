import CryptoKit
import Foundation
import ImageIO

/// A run of consecutive one-minute samples with the same app, window, URL and active/idle state.
public struct Segment: Equatable, Sendable {
    public var id: String
    public var samples: [Sample]
    public var sessionID: String?

    public var first: Sample { samples[0] }
    public var start: Date { samples[0].t }
    /// Each sample stands for one minute.
    public var end: Date { samples[samples.count - 1].t.addingTimeInterval(60) }
    public var seconds: TimeInterval { Double(samples.count) * 60 }
    public var isActive: Bool { samples[0].isActive }
}

public enum SegmentBuilder {
    public static func sampleID(_ s: Sample) -> String { "smp-\(Int(s.t.timeIntervalSince1970))" }

    /// `samples` must be sorted by time. `sessionOf` maps a sample to the session that contains it.
    public static func build(samples: [Sample], sessionOf: (Sample) -> String?) -> [Segment] {
        var out: [Segment] = []
        for s in samples {
            let session = sessionOf(s)
            if let last = out.last, let prev = last.samples.last, last.sessionID == session,
               prev.app == s.app, prev.appName == s.appName, prev.win == s.win, prev.url == s.url, prev.proj == s.proj,
               prev.isActive == s.isActive, s.t.timeIntervalSince(prev.t) <= 90 {
                out[out.count - 1].samples.append(s)
            } else {
                out.append(Segment(id: "seg-\(Int(s.t.timeIntervalSince1970))", samples: [s], sessionID: session))
            }
        }
        return out
    }
}

// MARK: - Schema

public struct ColumnSpec: Sendable {
    public var name: String
    /// string, integer, number, boolean, date (YYYY-MM-DD), datetime (ISO 8601 with UTC offset), json
    public var type: String
    public var description: String
    /// Model fields this column carries, as `Type.field` (checked by the schema test).
    public var sources: [String]

    init(_ name: String, _ type: String, _ description: String, _ sources: [String] = []) {
        self.name = name; self.type = type; self.description = description; self.sources = sources
    }
}

public struct TableSpec: Sendable {
    public var file: String
    public var recordType: String
    public var description: String
    /// Column → "file.column" it points to.
    public var links: [String: String]
    public var columns: [ColumnSpec]
}

public enum ExportSchema {
    public static let version = 1

    public static let clients = TableSpec(file: "clients.csv", recordType: "client",
        description: "One row per client. A client is the 'client' text on a project; projects sharing it share a client.",
        links: [:], columns: [
            .init("client_id", "string", "Stable id derived from the client name (client-<slug>)."),
            .init("name", "string", "Client name as typed in Settings. Empty for projects with no client.", ["Project.client"]),
            .init("project_count", "integer", "Projects that belong to this client."),
        ])

    public static let projects = TableSpec(file: "projects.csv", recordType: "project",
        description: "One row per project, including archived ones.",
        links: ["client_id": "clients.csv.client_id"], columns: [
            .init("project_id", "string", "Project id.", ["Project.id"]),
            .init("client_id", "string", "Client this project belongs to."),
            .init("name", "string", "Project name.", ["Project.name"]),
            .init("client", "string", "Client name.", ["Project.client"]),
            .init("color", "string", "Display colour, #RRGGBB.", ["Project.color"]),
            .init("rate", "number", "Hourly rate set on the project; empty = uses the default rate.", ["Project.rate"]),
            .init("effective_rate", "number", "Rate actually used (project rate or default).", ["WorklogSettings.defaultRate"]),
            .init("currency", "string", "ISO currency code.", ["WorklogSettings.currency"]),
            .init("archived", "boolean", "Archived projects are hidden from pickers.", ["Project.archived"]),
            .init("is_default", "boolean", "The fallback project for samples without a known project.", ["WorklogSettings.defaultProjectID"]),
            .init("is_current", "boolean", "The project new samples are stamped with right now.", ["WorklogSettings.currentProjectID"]),
            .init("icon", "string", "Emoji or letter shown for the project; empty = colour dot.", ["Project.icon"]),
            .init("image", "string", "File name of the project's picture in project-images/; empty = none.", ["Project.image"]),
            .init("repo_path", "string", "The project's repository folder; empty = none.", ["Project.repoPath"]),
            .init("keywords", "string", "Comma-separated words that suggest this project when seen in a window title or page address.", ["Project.keywords"]),
            .init("paid", "boolean", "False for a personal project, whose time is tracked but not billed.", ["Project.paid"]),
        ])

    public static let entries = TableSpec(file: "entries.csv", recordType: "entry",
        description: "Timesheet entries: one per project per local day (billable and non-billable kept apart), plus any split-off groups. Built from the counted sessions.",
        links: ["client_id": "clients.csv.client_id", "project_id": "projects.csv.project_id"], columns: [
            .init("entry_id", "string", "<local_date>_<project_id>_<b|n>[_<group>].", ["TimesheetStore.notes", "TimesheetStore.groups"]),
            .init("local_date", "date", "Local calendar day of the entry."),
            .init("client_id", "string", "Client."),
            .init("client", "string", "Client name."),
            .init("project_id", "string", "Project."),
            .init("project", "string", "Project name."),
            .init("group", "string", "Group label when the entry was split off; empty for the day's main entry."),
            .init("start", "datetime", "Start of the first session."),
            .init("end", "datetime", "End of the last session."),
            .init("duration_seconds", "integer", "Worked time: the sum of the sessions (less than end - start when there were breaks)."),
            .init("duration_hours", "number", "duration_seconds / 3600, 4 decimals."),
            .init("rounded_seconds_6min", "integer", "duration_seconds rounded to the nearest 6 minutes (never down to zero)."),
            .init("rounded_hours_6min", "number", "rounded_seconds_6min / 3600."),
            .init("billable", "boolean", "Whether the entry is billable."),
            .init("invoiced", "string", "yes, no or partial (some sessions invoiced)."),
            .init("session_count", "integer", "Sessions in the entry."),
            .init("customer_note", "string", "Note shown to the client.", ["EntryNote.customerNote"]),
            .init("internal_note", "string", "Private note.", ["EntryNote.internalNote"]),
            .init("check_missing_note", "boolean", "True when there is no customer note."),
            .init("check_under_15_min", "boolean", "True when duration_seconds < 900."),
            .init("check_tool_name_in_note", "boolean", "True when the customer note names an app or tool."),
            .init("tool_names_found", "string", "The names found, separated by '; '.", ["WorklogSettings.toolNameExceptions"]),
        ])

    public static let sessions = TableSpec(file: "sessions.csv", recordType: "session",
        description: "Work sessions: runs of activity joined across gaps shorter than the idle threshold, cut at project changes, midnight and manual splits, with the user's edits applied; plus manual entries. Includes deleted and not-work sessions (counted = false).",
        links: ["entry_id": "entries.csv.entry_id", "project_id": "projects.csv.project_id"], columns: [
            .init("session_id", "string", "a-<epoch of automatic start> or m-<manual entry id>.", ["Entries.edits", "Entries.manual", "ManualEntry.id"]),
            .init("entry_id", "string", "Timesheet entry it counts toward; empty when not counted."),
            .init("project_id", "string", "Project after edits.", ["SessionEdit.projectID", "ManualEntry.projectID"]),
            .init("local_date", "date", "Local day of the start."),
            .init("kind", "string", "automatic or manual."),
            .init("anchor", "datetime", "Automatic start before any edit (the session's identity)."),
            .init("start", "datetime", "Start after edits.", ["SessionEdit.start", "ManualEntry.start"]),
            .init("end", "datetime", "End after edits.", ["SessionEdit.end", "ManualEntry.end"]),
            .init("duration_seconds", "integer", "end - start."),
            .init("duration_hours", "number", "duration_seconds / 3600, 4 decimals."),
            .init("title", "string", "Title shown in the app (custom title if set, otherwise the automatic one)."),
            .init("auto_title", "string", "Automatic title: dominant app and window.", ["ManualEntry.title"]),
            .init("custom_title", "string", "Title typed by the user.", ["SessionEdit.title"]),
            .init("billable", "boolean", "Billable flag.", ["SessionEdit.billable", "ManualEntry.billable"]),
            .init("invoiced", "boolean", "Invoiced flag.", ["SessionEdit.invoiced", "ManualEntry.invoiced"]),
            .init("not_work", "boolean", "Marked 'not work' by the user.", ["SessionEdit.notWork"]),
            .init("deleted", "boolean", "Hidden by the user (soft delete; raw samples are kept).", ["SessionEdit.deleted"]),
            .init("counted", "boolean", "Counts toward totals (not deleted, not 'not work', and it has a project)."),
            .init("times_edited", "boolean", "Start or end was adjusted by hand."),
            .init("starts_at_user_split", "boolean", "Begins at a split point the user added.", ["Entries.splits"]),
            .init("project_assignment", "string", "How the project was chosen: manual (edited), stamped (project selected when the samples were taken) or default."),
            .init("sample_count", "integer", "Raw samples inside the session."),
        ])

    public static let segments = TableSpec(file: "segments.csv", recordType: "segment",
        description: "Raw activity: one row per run of consecutive one-minute samples with the same app, window, URL and active/idle state. Segments outside any session have an empty session_id.",
        links: ["session_id": "sessions.csv.session_id", "entry_id": "entries.csv.entry_id", "project_id": "projects.csv.project_id"], columns: [
            .init("segment_id", "string", "seg-<epoch of first sample>."),
            .init("session_id", "string", "Session containing it, if any."),
            .init("entry_id", "string", "Timesheet entry, if the session is counted."),
            .init("project_id", "string", "Project of the session; for segments outside sessions, the stamped project."),
            .init("local_date", "date", "Local day (as recorded with the sample)."),
            .init("start", "datetime", "Time of the first sample."),
            .init("end", "datetime", "Time of the last sample plus one minute."),
            .init("duration_seconds", "integer", "sample_count x 60."),
            .init("duration_hours", "number", "duration_seconds / 3600, 4 decimals."),
            .init("sample_count", "integer", "Samples in the run."),
            .init("state", "string", "active (input in the last minute) or idle."),
            .init("app_bundle_id", "string", "Frontmost app's bundle id.", ["Sample.app"]),
            .init("app_name", "string", "Frontmost app's name.", ["Sample.appName"]),
            .init("window_title", "string", "Focused window title or browser tab title (max 300 chars). '[redacted]' when exported with redaction.", ["Sample.win"]),
            .init("url", "string", "Browser tab URL, when browser-tab capture is on. File paths are not recorded.", ["Sample.url"]),
            .init("stamped_project_id", "string", "Project selected in the app when the samples were taken.", ["Sample.proj"]),
            .init("assignment", "string", "manual, stamped or default (see sessions.csv); 'none' outside sessions. There are no rule-based assignments."),
        ])

    public static let samples = TableSpec(file: "samples.csv", recordType: "sample",
        description: "Every raw sample exactly as logged, one per minute while the screen is unlocked and tracking is not paused.",
        links: ["segment_id": "segments.csv.segment_id", "session_id": "sessions.csv.session_id"], columns: [
            .init("sample_id", "string", "smp-<epoch>."),
            .init("segment_id", "string", "Segment it belongs to."),
            .init("session_id", "string", "Session containing it, if any."),
            .init("t", "datetime", "When the sample was taken.", ["Sample.t"]),
            .init("local_date", "date", "Local day at the time."),
            .init("utc_offset_seconds", "integer", "UTC offset in effect when the sample was taken.", ["Sample.tz"]),
            .init("idle_seconds", "integer", "Seconds since the last keyboard or mouse input.", ["Sample.idle"]),
            .init("active", "boolean", "idle_seconds < 60."),
            .init("app_bundle_id", "string", "Frontmost app's bundle id.", ["Sample.app"]),
            .init("app_name", "string", "Frontmost app's name.", ["Sample.appName"]),
            .init("window_title", "string", "Window or tab title.", ["Sample.win"]),
            .init("url", "string", "Browser tab URL.", ["Sample.url"]),
            .init("stamped_project_id", "string", "Project selected at capture time.", ["Sample.proj"]),
            .init("screenshot_file", "string", "Screenshot file name (HHmm.heic) if one was taken with this sample.", ["Sample.shot"]),
        ])

    public static let screenshots = TableSpec(file: "screenshots.csv", recordType: "screenshot",
        description: "One row per screenshot referenced by a sample. Old screenshots are deleted after the retention period, so file_exists can be false.",
        links: ["sample_id": "samples.csv.sample_id", "segment_id": "segments.csv.segment_id", "session_id": "sessions.csv.session_id", "entry_id": "entries.csv.entry_id"], columns: [
            .init("screenshot_id", "string", "shot-<local_date>-<HHmm>."),
            .init("sample_id", "string", "Sample it was taken with."),
            .init("segment_id", "string", "Segment."),
            .init("session_id", "string", "Session, if any."),
            .init("entry_id", "string", "Timesheet entry, if any."),
            .init("captured_at", "datetime", "Capture time."),
            .init("local_date", "date", "Local day."),
            .init("absolute_path", "string", "Path on this Mac."),
            .init("relative_path", "string", "Path inside the export when files were copied; otherwise empty."),
            .init("width", "integer", "Pixels; empty if the file is missing."),
            .init("height", "integer", "Pixels; empty if the file is missing."),
            .init("file_size_bytes", "integer", "Size on disk."),
            .init("sha256", "string", "SHA-256 of the file."),
            .init("file_exists", "boolean", "Whether the file is still on disk."),
        ])

    public static let breaks = TableSpec(file: "breaks_idle.csv", recordType: "break",
        description: "Derived, not stored: idle stretches inside sessions (no input, but shorter than the idle threshold, so they count as work) and gaps between one session and the next on the same day (not counted).",
        links: ["session_id": "sessions.csv.session_id", "next_session_id": "sessions.csv.session_id"], columns: [
            .init("break_id", "string", "idle-<epoch> or gap-<epoch>."),
            .init("kind", "string", "idle_in_session or gap_between_sessions."),
            .init("local_date", "date", "Local day."),
            .init("start", "datetime", "Start."),
            .init("end", "datetime", "End."),
            .init("duration_seconds", "integer", "Length."),
            .init("duration_hours", "number", "Length in hours."),
            .init("session_id", "string", "Session it is inside (idle) or that ended before it (gap)."),
            .init("next_session_id", "string", "Session that starts after a gap."),
            .init("counted_as_work", "boolean", "True for idle inside a session."),
        ])

    public static let rules = TableSpec(file: "rules.csv", recordType: "rule",
        description: "Auto-assign rules. Worklog has no user-defined rules; the single built-in behaviour is listed for completeness.",
        links: ["project_id": "projects.csv.project_id"], columns: [
            .init("rule_id", "string", "Rule id."),
            .init("kind", "string", "builtin."),
            .init("description", "string", "What the rule does."),
            .init("project_id", "string", "Fallback project."),
            .init("idle_threshold_minutes", "integer", "Gap that ends a session.", ["WorklogSettings.idleThresholdMinutes"]),
        ])

    public static let edits = TableSpec(file: "edits.csv", recordType: "edit",
        description: "Manual changes. kind=overlay rows are the edits currently in force (one per changed field, no timestamps were recorded for these). kind=change rows are the history logged since change logging was added, one per changed field, for changes made in the app (source=app) or by an agent (source=mcp).",
        links: [:], columns: [
            .init("edit_id", "string", "Row id.", ["ChangeRecord.id"]),
            .init("kind", "string", "overlay, split or change."),
            .init("time", "datetime", "When the change was made; empty for overlays.", ["ChangeRecord.time"]),
            .init("source", "string", "app or mcp.", ["ChangeRecord.source"]),
            .init("tool", "string", "MCP tool name, or 'edit' for the app.", ["ChangeRecord.tool"]),
            .init("arguments", "json", "Arguments the tool was called with.", ["ChangeRecord.arguments"]),
            .init("file", "string", "entries, timesheet or settings.", ["FieldChange.file"]),
            .init("target", "string", "Session id, entry id or top-level key the change applies to."),
            .init("field", "string", "Field path.", ["FieldChange.path", "ChangeRecord.changes"]),
            .init("before", "json", "Value before (empty = not set).", ["FieldChange.before"]),
            .init("after", "json", "Value after (empty = removed).", ["FieldChange.after"]),
            .init("reverts", "string", "For an undo: the change id it took back.", ["ChangeRecord.reverts"]),
        ])

    public static let invoices = TableSpec(file: "invoices.csv", recordType: "invoice",
        description: "Worklog does not create invoices; it only has an 'invoiced' flag on sessions (see sessions.csv) and payments (payments.csv). This file has a header and no rows.",
        links: [:], columns: [
            .init("invoice_id", "string", "Unused."),
            .init("note", "string", "Unused."),
        ])

    public static let payments = TableSpec(file: "payments.csv", recordType: "payment",
        description: "Income recorded by hand in Reports.",
        links: ["project_id": "projects.csv.project_id"], columns: [
            .init("payment_id", "string", "Payment id.", ["Payment.id", "Entries.payments"]),
            .init("date", "datetime", "Date received.", ["Payment.date"]),
            .init("local_date", "date", "Local day."),
            .init("amount", "number", "Amount.", ["Payment.amount"]),
            .init("currency", "string", "ISO currency code."),
            .init("project_id", "string", "Project, or empty when not tied to one.", ["Payment.projectID"]),
            .init("note", "string", "Note.", ["Payment.note"]),
        ])

    public static let daily = TableSpec(file: "daily_summary.csv", recordType: "day",
        description: "One row per local day per client.",
        links: ["client_id": "clients.csv.client_id"], columns: [
            .init("local_date", "date", "Local day."),
            .init("client_id", "string", "Client."),
            .init("client", "string", "Client name."),
            .init("entry_count", "integer", "Timesheet entries that day."),
            .init("duration_seconds", "integer", "Exact worked time."),
            .init("duration_hours", "number", "Exact hours, 4 decimals."),
            .init("rounded_seconds_6min", "integer", "Day total rounded to 6 minutes."),
            .init("rounded_hours_6min", "number", "Rounded hours."),
            .init("billable_seconds", "integer", "Billable part, exact."),
            .init("billable_rounded_hours_6min", "number", "Billable part rounded to 6 minutes, in hours."),
            .init("report_rounding_minutes", "integer", "The rounding chosen in Settings for reports and the PDF (0 = none).", ["WorklogSettings.roundingMinutes"]),
            .init("customer_notes", "string", "Customer notes of the day's entries, joined with ' | '."),
            .init("internal_notes", "string", "Internal notes, joined with ' | '."),
            .init("issue_count", "integer", "Failed checks across the day's entries."),
        ])

    public static let all = TableSpec(file: "all.csv", recordType: "",
        description: "Optional single file in long format: every row of clients, projects, entries, sessions, segments, screenshots, breaks and payments (not raw samples), with shared columns and the full row as JSON.",
        links: [:], columns: [
            .init("record_type", "string", "client, project, entry, session, segment, screenshot, break or payment."),
            .init("id", "string", "The record's id in its own file."),
            .init("parent_type", "string", "Type of the parent record."),
            .init("parent_id", "string", "Id of the parent record."),
            .init("entry_id", "string", "Timesheet entry, where it applies."),
            .init("local_date", "date", "Local day, where it applies."),
            .init("start", "datetime", "Start, where it applies."),
            .init("end", "datetime", "End, where it applies."),
            .init("duration_seconds", "integer", "Length, where it applies."),
            .init("data", "json", "Every column of the record's own file, as a JSON object."),
        ])

    public static let tables = [clients, projects, entries, sessions, segments, samples, screenshots, breaks, rules, edits,
                                invoices, payments, daily]

    /// Where the fields that are not table columns end up (all inside settings.json).
    public static let settingsSources: [String] = {
        let keys = ["idleThresholdMinutes", "captureWindowTitles", "captureBrowserTabs", "screenshotsEnabled",
                    "screenshotIntervalMinutes", "screenshotRetentionDays", "excludedApps", "userName", "defaultRate", "currency",
                    "roundingMinutes", "projects", "defaultProjectID", "currentProjectID", "pausedUntil",
                    "pausedIndefinitely", "onboardingDone", "mcpEnabled", "mcpReadOnly", "mcpScreenshots", "llmNotesEnabled",
                    "llmModel", "onDeviceNotes", "toolNameExceptions", "askWhichJob", "askWithOneProject", "askAfterMinutes", "suggestSwitch", "lastJobID",
                    "projectChosenAt"]
        return keys.map { "WorklogSettings." + $0 }
    }()

    /// Every `Type.field` the export accounts for.
    public static var coveredFields: Set<String> {
        Set(tables.flatMap { $0.columns.flatMap(\.sources) } + settingsSources)
    }

    public static func json(options: FullExport.Options, generated: Date, timeZone: TimeZone, includeAll: Bool) -> JSONValue {
        func table(_ t: TableSpec) -> JSONValue {
            .object([
                "file": .string(t.file), "description": .string(t.description),
                "primary_key": .string(t.columns[0].name),
                "links": .object(t.links.mapValues { .string($0) }),
                "columns": .array(t.columns.map { c in
                    .object(["name": .string(c.name), "type": .string(c.type), "description": .string(c.description),
                             "source_fields": .array(c.sources.map { .string($0) })])
                }),
            ])
        }
        return .object([
            "schema_version": .number(Double(version)),
            "generated_at": .string(Timestamp.format(generated, tz: timeZone.secondsFromGMT(for: generated))),
            "time_zone": .string(timeZone.identifier),
            "encoding": "UTF-8 with byte-order mark (so Excel reads it correctly); open with 'utf-8-sig' in scripts",
            "csv": "RFC 4180: comma separated, CRLF line ends, fields with commas, quotes or line breaks are quoted, quotes doubled",
            "types": [
                "datetime": "ISO 8601 with UTC offset, e.g. 2026-12-04T14:35:00-05:00",
                "date": "YYYY-MM-DD in local time",
                "boolean": "true or false",
                "duration": "seconds (integer) and decimal hours side by side",
                "json": "a JSON value in one cell",
            ],
            "options": options.json,
            "tables": .array((tables + (includeAll ? [all] : [])).map(table)),
            "settings_json": [
                "file": "settings.json",
                "description": "settings: every key of the app's settings.json. preferences: values kept in macOS preferences. storage: where the data lives on this Mac.",
                "source_fields": .array(settingsSources.map { .string($0) }),
            ],
        ])
    }
}

// MARK: - CSV writer

/// Streams rows to disk through a small buffer.
final class CSVWriter {
    private let handle: FileHandle
    private var buffer = Data()
    private let width: Int
    private(set) var rows = 0

    init?(url: URL, header: [String]) {
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let h = try? FileHandle(forWritingTo: url) else { return nil }
        handle = h
        width = header.count
        buffer.append(contentsOf: [0xEF, 0xBB, 0xBF])
        append(header)
    }

    static func field(_ s: String) -> String {
        s.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) || s.hasPrefix(" ") || s.hasSuffix(" ")
            ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }

    private func append(_ values: [String]) {
        precondition(values.count == width, "row has \(values.count) values, header has \(width)")
        buffer.append(contentsOf: values.map(Self.field).joined(separator: ",").utf8)
        buffer.append(contentsOf: [0x0D, 0x0A])
        if buffer.count > 64 * 1024 { flush() }
    }

    func row(_ values: [String]) { append(values); rows += 1 }

    func flush() {
        if !buffer.isEmpty { try? handle.write(contentsOf: buffer); buffer.removeAll(keepingCapacity: true) }
    }

    func close() { flush(); try? handle.close() }
}

// MARK: - Export

public enum FullExport {
    public struct Options: Sendable {
        /// `[from, to)`.
        public var from: Date
        public var to: Date
        /// nil = all.
        public var projectIDs: Set<String>?
        /// Client names; nil = all.
        public var clients: Set<String>?
        /// Copy screenshot files into the export (default: paths only).
        public var copyScreenshots = false
        /// Replace window titles and URLs with "[redacted]".
        public var redact = false
        /// Also write all.csv.
        public var includeAll = true
        /// Zip the folder when done.
        public var zip = false

        public init(from: Date, to: Date) { self.from = from; self.to = to }

        var json: JSONValue {
            let tz = TimeZone.current
            return .object([
                "from": .string(Timestamp.format(from, tz: tz.secondsFromGMT(for: from))),
                "to_exclusive": .string(Timestamp.format(to, tz: tz.secondsFromGMT(for: to))),
                "project_ids": projectIDs.map { .array($0.sorted().map { .string($0) }) } ?? .null,
                "clients": clients.map { .array($0.sorted().map { .string($0) }) } ?? .null,
                "screenshot_files_copied": .bool(copyScreenshots),
                "window_titles_and_urls_redacted": .bool(redact),
            ])
        }
    }

    public struct Result: Sendable {
        /// The folder, or the .zip when `zip` was set.
        public var url: URL
        public var rowCounts: [String: Int]
        public var cancelled: Bool
    }

    public static let redacted = "[redacted]"

    public static func clientID(_ name: String) -> String {
        let slug = name.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return "client-" + (slug.isEmpty ? "none" : slug)
    }

    static func ts(_ date: Date, _ tz: TimeZone) -> String { Timestamp.format(date, tz: tz.secondsFromGMT(for: date)) }
    static func hours(_ seconds: TimeInterval) -> String { String(format: "%.4f", seconds / 3600) }
    static func int(_ seconds: TimeInterval) -> String { String(Int(seconds.rounded())) }
    static func bool(_ b: Bool) -> String { b ? "true" : "false" }

    /// Writes the export into a new folder inside `parent`. Runs synchronously: call it off the main thread.
    /// `progress` gets a fraction 0...1 and a short message; return false from `shouldContinue` to cancel.
    public static func run(options: Options, into parent: URL, state: WorklogState = .load(), calendar: Calendar = .current,
                           now: Date = Date(), progress: (Double, String) -> Void = { _, _ in },
                           shouldContinue: () -> Bool = { true }) throws -> Result {
        let fm = FileManager.default
        let tz = calendar.timeZone
        let settings = state.settings
        let lastDay = calendar.date(byAdding: .day, value: -1, to: options.to) ?? options.to
        var name = "Worklog export \(Timesheet.day(options.from, calendar: calendar)) to \(Timesheet.day(lastDay, calendar: calendar))"
        var dir = parent.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: dir.path) || fm.fileExists(atPath: dir.path + ".zip") {
            name = name.replacingOccurrences(of: " (\(n - 1))", with: "") + " (\(n))"
            dir = parent.appendingPathComponent(name, isDirectory: true)
            n += 1
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        // Which projects are in scope.
        let projects = settings.projects.filter { p in
            (options.projectIDs?.contains(p.id) ?? true) && (options.clients?.contains(p.client) ?? true)
        }
        let allowed = Set(projects.map(\.id))
        let filtered = options.projectIDs != nil || options.clients != nil
        let known = Set(settings.projects.map(\.id))
        func stampedProject(_ s: Sample) -> String { s.proj.flatMap { known.contains($0) ? $0 : nil } ?? settings.defaultProjectID }
        func title(_ s: String?) -> String { guard let s, !s.isEmpty else { return "" }; return options.redact ? redacted : s }

        var writers: [String: CSVWriter] = [:]
        func open(_ t: TableSpec) throws -> CSVWriter {
            guard let w = CSVWriter(url: dir.appendingPathComponent(t.file), header: t.columns.map(\.name)) else {
                throw CocoaError(.fileWriteUnknown)
            }
            writers[t.file] = w
            return w
        }
        let allWriter = options.includeAll ? try open(ExportSchema.all) : nil
        /// Writes a row and mirrors it into all.csv.
        func emit(_ t: TableSpec, _ w: CSVWriter, _ values: [String], parent: (String, String)? = nil, mirror: Bool = true) {
            w.row(values)
            guard mirror, let allWriter else { return }
            var data: [String: JSONValue] = [:]
            var byName: [String: String] = [:]
            for (c, v) in zip(t.columns, values) { byName[c.name] = v; if !v.isEmpty { data[c.name] = .string(v) } }
            allWriter.row([t.recordType, values[0], parent?.0 ?? "", parent?.1 ?? "", byName["entry_id"] ?? (t.recordType == "entry" ? values[0] : ""),
                           byName["local_date"] ?? "", byName["start"] ?? byName["captured_at"] ?? byName["date"] ?? "", byName["end"] ?? "",
                           byName["duration_seconds"] ?? "", JSONValue.object(data).text()])
        }

        // clients.csv, projects.csv
        let clientsW = try open(ExportSchema.clients)
        var clientNames: [String] = []
        for p in projects where !clientNames.contains(p.client) { clientNames.append(p.client) }
        for c in clientNames {
            emit(ExportSchema.clients, clientsW, [clientID(c), c, String(projects.filter { $0.client == c }.count)])
        }
        let projectsW = try open(ExportSchema.projects)
        for p in projects {
            emit(ExportSchema.projects, projectsW, [
                p.id, clientID(p.client), p.name, p.client, p.color, p.rate.map { String($0) } ?? "",
                String(settings.rate(for: p.id)), settings.currency, bool(p.archived), bool(p.id == settings.defaultProjectID),
                bool(p.id == settings.currentProjectID),
                p.icon ?? "", p.image ?? "", p.repoPath ?? "", p.keywords.joined(separator: ", "), bool(p.paid),
            ], parent: ("client", clientID(p.client)))
        }

        let entriesW = try open(ExportSchema.entries), sessionsW = try open(ExportSchema.sessions)
        let segmentsW = try open(ExportSchema.segments), samplesW = try open(ExportSchema.samples)
        let shotsW = try open(ExportSchema.screenshots), breaksW = try open(ExportSchema.breaks)
        let dailyW = try open(ExportSchema.daily)

        // Day by day, so memory stays flat however long the range is.
        var days: [Date] = []
        var d = calendar.startOfDay(for: options.from)
        while d < options.to { days.append(d); guard let next = calendar.date(byAdding: .day, value: 1, to: d) else { break }; d = next }
        var logCache: [String: [Sample]] = [:]
        var cacheOrder: [String] = []
        func read(_ day: String) -> [Sample] {
            if let hit = logCache[day] { return hit }
            let samples = LogReader.read(day: day)
            logCache[day] = samples
            cacheOrder.append(day)
            if cacheOrder.count > 4 { logCache[cacheOrder.removeFirst()] = nil }
            return samples
        }
        var cancelled = false

        for (index, dayStart) in days.enumerated() {
            guard shouldContinue() else { cancelled = true; break }
            let dayName = Timesheet.day(dayStart, calendar: calendar)
            progress(Double(index) / Double(max(1, days.count)) * 0.95, dayName)
            let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
            let sessions = SessionLoader.sessions(from: max(dayStart, options.from), to: min(dayEnd, options.to), settings: settings,
                                                  entries: state.entries, calendar: calendar, read: read)
                .filter { allowed.contains($0.projectID) }
            let dayEntries = Timesheet.entries(sessions: sessions, store: state.timesheet, settings: settings, calendar: calendar)
            var entryOf: [String: String] = [:]   // session id → entry id
            for e in dayEntries { for s in e.sessions { entryOf[s.id] = e.id } }

            for e in dayEntries {
                let p = settings.project(e.projectID)
                let checks = e.checks
                emit(ExportSchema.entries, entriesW, [
                    e.id, e.day, clientID(p?.client ?? ""), p?.client ?? "", e.projectID, p?.name ?? "", e.key.group ?? "",
                    ts(e.start, tz), ts(e.end, tz), int(e.seconds), hours(e.seconds), int(e.roundedSeconds6), hours(e.roundedSeconds6),
                    bool(e.billable), e.invoiced.rawValue, String(e.sessions.count), e.customerNote, e.internalNote,
                    bool(checks.contains(.missingNote)), bool(checks.contains(.under15Minutes)), bool(checks.contains(.toolNameInNote)),
                    e.toolNames.joined(separator: "; "),
                ], parent: ("project", e.projectID))
            }

            // daily_summary.csv
            for c in clientNames {
                let list = dayEntries.filter { settings.project($0.projectID)?.client == c }
                guard !list.isEmpty else { continue }
                let total = list.reduce(0) { $0 + $1.seconds }
                let billable = list.filter(\.billable).reduce(0) { $0 + $1.seconds }
                dailyW.row([
                    dayName, clientID(c), c, String(list.count), int(total), hours(total),
                    int(ReportMath.round(total, toMinutes: 6)), hours(ReportMath.round(total, toMinutes: 6)),
                    int(billable), hours(ReportMath.round(billable, toMinutes: 6)), String(settings.roundingMinutes),
                    list.map(\.customerNote).filter { !$0.isEmpty }.joined(separator: " | "),
                    list.map(\.internalNote).filter { !$0.isEmpty }.joined(separator: " | "),
                    String(list.reduce(0) { $0 + $1.checks.count }),
                ])
            }

            // sessions.csv
            var sessionOfSample: [Int: WorkSession] = [:]
            for s in sessions {
                let edit = s.isManual ? nil : state.entries.edit(for: s.anchor)
                let assignment = s.isManual || edit?.projectID != nil ? "manual"
                    : (s.samples.contains { $0.proj == s.projectID } ? "stamped" : "default")
                let auto = options.redact && !s.isManual ? (s.samples.first(where: \.isActive) ?? s.samples.first)?.displayApp ?? "Work session" : s.autoTitle
                emit(ExportSchema.sessions, sessionsW, [
                    s.id, entryOf[s.id] ?? "", s.projectID, Timesheet.day(s.start, calendar: calendar), s.isManual ? "manual" : "automatic",
                    ts(s.anchor, tz), ts(s.start, tz), ts(s.end, tz), int(s.duration), hours(s.duration),
                    s.customTitle ?? auto, auto, s.customTitle ?? "", bool(s.billable), bool(s.invoiced), bool(s.notWork),
                    bool(s.deleted), bool(s.counted), bool(edit?.start != nil || edit?.end != nil),
                    bool(!s.isManual && state.entries.splits.contains { Entries.key($0) == Entries.key(s.anchor) }),
                    assignment, String(s.samples.count),
                ], parent: entryOf[s.id].map { ("entry", $0) })
                for sample in s.samples { sessionOfSample[Int(sample.t.timeIntervalSince1970)] = s }
            }

            // gaps between sessions
            let ordered = sessions.filter { !$0.deleted }.sorted { $0.start < $1.start }
            for (a, b) in zip(ordered, ordered.dropFirst()) where b.start > a.end {
                let gap = b.start.timeIntervalSince(a.end)
                emit(ExportSchema.breaks, breaksW, [
                    "gap-\(Int(a.end.timeIntervalSince1970))", "gap_between_sessions", dayName, ts(a.end, tz), ts(b.start, tz),
                    int(gap), hours(gap), a.id, b.id, "false",
                ], parent: ("session", a.id))
            }

            // segments.csv, samples.csv, screenshots.csv
            let raw = read(dayName).filter { $0.t >= options.from && $0.t < options.to }.sorted { $0.t < $1.t }
            let inScope = raw.filter { s in
                if let session = sessionOfSample[Int(s.t.timeIntervalSince1970)] { return allowed.contains(session.projectID) }
                // Outside any exported session: keep unless a filter excludes its stamped project.
                return !filtered || allowed.contains(stampedProject(s))
            }
            let segments = SegmentBuilder.build(samples: inScope) { sessionOfSample[Int($0.t.timeIntervalSince1970)]?.id }
            // Two samples can land in the same second (a permission check plus the regular run); keep ids unique.
            var usedIDs = Set<String>()
            func unique(_ id: String) -> String {
                var out = id, n = 2
                while !usedIDs.insert(out).inserted { out = "\(id)-\(n)"; n += 1 }
                return out
            }
            for var seg in segments {
                guard shouldContinue() else { cancelled = true; break }
                seg.id = unique(seg.id)
                let f = seg.first
                let session = sessionOfSample[Int(f.t.timeIntervalSince1970)]
                let entryID = session.flatMap { entryOf[$0.id] } ?? ""
                let stz = TimeZone(secondsFromGMT: f.tz) ?? tz
                let edit = session.flatMap { $0.isManual ? nil : state.entries.edit(for: $0.anchor) }
                let assignment = session == nil ? "none" : (edit?.projectID != nil ? "manual" : (f.proj == session?.projectID ? "stamped" : "default"))
                emit(ExportSchema.segments, segmentsW, [
                    seg.id, seg.sessionID ?? "", entryID, session?.projectID ?? stampedProject(f), f.day, ts(seg.start, stz), ts(seg.end, stz),
                    int(seg.seconds), hours(seg.seconds), String(seg.samples.count), seg.isActive ? "active" : "idle",
                    f.app ?? "", f.appName ?? "", title(f.win), title(f.url), f.proj ?? "", assignment,
                ], parent: seg.sessionID.map { ("session", $0) })
                if !seg.isActive, let sid = seg.sessionID {
                    emit(ExportSchema.breaks, breaksW, [
                        "idle-\(Int(seg.start.timeIntervalSince1970))", "idle_in_session", f.day, ts(seg.start, stz), ts(seg.end, stz),
                        int(seg.seconds), hours(seg.seconds), sid, "", "true",
                    ], parent: ("session", sid))
                }
                for s in seg.samples {
                    let sampleID = unique(SegmentBuilder.sampleID(s))
                    samplesW.row([
                        sampleID, seg.id, seg.sessionID ?? "", Timestamp.format(s.t, tz: s.tz), s.day, String(s.tz),
                        String(s.idle), bool(s.isActive), s.app ?? "", s.appName ?? "", title(s.win), title(s.url), s.proj ?? "", s.shot ?? "",
                    ])
                    guard let shot = s.shot else { continue }
                    let file = Paths.screenshot(day: s.day, name: shot)
                    let info = fileInfo(file)
                    var relative = ""
                    if options.copyScreenshots, info.exists {
                        let dest = dir.appendingPathComponent("screenshots/\(s.day)", isDirectory: true)
                        try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
                        if (try? fm.copyItem(at: file, to: dest.appendingPathComponent(shot))) != nil { relative = "screenshots/\(s.day)/\(shot)" }
                    }
                    emit(ExportSchema.screenshots, shotsW, [
                        "shot-\(s.day)-\((shot as NSString).deletingPathExtension)", sampleID, seg.id, seg.sessionID ?? "",
                        entryID, Timestamp.format(s.t, tz: s.tz), s.day, file.path, relative, info.width.map(String.init) ?? "",
                        info.height.map(String.init) ?? "", info.size.map(String.init) ?? "", info.sha256 ?? "", bool(info.exists),
                    ], parent: ("segment", seg.id))
                }
            }
            if cancelled { break }
        }

        if !cancelled {
            progress(0.96, "Finishing")
            // rules.csv
            let rulesW = try open(ExportSchema.rules)
            rulesW.row(["builtin-current-project", "builtin",
                        "Each sample is stamped with the project selected in the app when it was taken; unknown or missing projects fall back to the default project. A session's project can then be changed by hand.",
                        settings.defaultProjectID, String(settings.idleThresholdMinutes)])

            // edits.csv
            let editsW = try open(ExportSchema.edits)
            for (key, edit) in state.entries.edits.sorted(by: { $0.key < $1.key }) {
                guard let epoch = Double(key) else { continue }
                let when = Date(timeIntervalSince1970: epoch)
                guard when >= options.from, when < options.to, case .object(let fields) = JSONValue.from(edit) else { continue }
                for (field, value) in fields.sorted(by: { $0.key < $1.key }) {
                    let shown = options.redact && field == "title" ? redacted : value.text()
                    editsW.row(["ovl-\(key)-\(field)", "overlay", "", "", "", "", "entries", "a-" + key, field, "", shown, ""])
                }
            }
            for split in state.entries.splits.sorted() where split >= options.from && split < options.to {
                editsW.row(["split-\(Entries.key(split))", "split", "", "", "", "", "entries", "a-" + Entries.key(split), "splits", "", "\"\(ts(split, tz))\"", ""])
            }
            // A change belongs to the export when it was made in the range or is about something in it.
            func concerns(_ record: ChangeRecord) -> Bool {
                if record.time >= options.from && record.time < options.to { return true }
                return record.changes.contains { c in
                    guard c.path.count > 1 else { return false }
                    var when: Date?
                    if c.file == .timesheet, c.path[0] == "notes" { when = EntryKey(id: c.path[1]).flatMap { SessionLoader.date(day: $0.day, calendar: calendar) } }
                    if c.file == .timesheet, c.path[0] == "groups" || c.file == .entries, c.path[0] == "edits" {
                        when = Double(c.path[1].replacingOccurrences(of: "a-", with: "")).map { Date(timeIntervalSince1970: $0) }
                    }
                    return when.map { $0 >= options.from && $0 < options.to } ?? false
                }
            }
            for record in ChangeLog.readAll() where concerns(record) {
                for (i, c) in record.changes.enumerated() {
                    editsW.row([
                        "\(record.id)-\(i)", "change", ts(record.time, tz), record.source, record.tool,
                        i == 0 ? (options.redact ? "" : record.arguments?.text() ?? "") : "", c.file.rawValue,
                        c.path.count > 1 ? c.path[1] : (c.path.first ?? ""), c.path.joined(separator: "."),
                        options.redact ? "" : c.before?.text() ?? "", options.redact ? "" : c.after?.text() ?? "", record.reverts ?? "",
                    ])
                }
            }

            _ = try open(ExportSchema.invoices)
            let paymentsW = try open(ExportSchema.payments)
            for p in state.entries.payments.sorted(by: { $0.date < $1.date })
            where p.date >= options.from && p.date < options.to && (p.projectID.map { allowed.contains($0) } ?? !filtered) {
                emit(ExportSchema.payments, paymentsW, [p.id, ts(p.date, tz), Timesheet.day(p.date, calendar: calendar), String(p.amount),
                                                        settings.currency, p.projectID ?? "", p.note],
                     parent: p.projectID.map { ("project", $0) })
            }
        }

        var counts: [String: Int] = [:]
        for (file, w) in writers { w.close(); counts[file] = w.rows }

        // settings.json
        let prefs = UserDefaults(suiteName: WorklogInfo.bundleID)
        var preferences: [String: JSONValue] = [:]
        if let slots = prefs?.dictionary(forKey: "appColorSlots") as? [String: Int] {
            preferences["appColorSlots"] = .object(slots.mapValues { .number(Double($0)) })
        }
        let settingsOut: JSONValue = .object([
            "settings": JSONValue.from(settings),
            "preferences": .object(preferences),
            "storage": [
                "data_folder": .string(Paths.root.path), "logs": .string(Paths.logs.path),
                "screenshots": .string(Paths.screenshots.path), "format": "JSON files and one JSON-lines log per day; no database",
            ],
        ])
        try Data(settingsOut.text(pretty: true).utf8).write(to: dir.appendingPathComponent("settings.json"))
        try Data(ExportSchema.json(options: options, generated: now, timeZone: tz, includeAll: options.includeAll).text(pretty: true).utf8)
            .write(to: dir.appendingPathComponent("schema.json"))
        try Data(readme(options: options, counts: counts, now: now, tz: tz, cancelled: cancelled).utf8)
            .write(to: dir.appendingPathComponent("README.md"))

        var result = dir
        if options.zip, !cancelled {
            progress(0.98, "Compressing")
            let zip = URL(fileURLWithPath: dir.path + ".zip")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-c", "-k", "--keepParent", dir.path, zip.path]
            try p.run()
            p.waitUntilExit()
            if p.terminationStatus == 0 { try? fm.removeItem(at: dir); result = zip }
        }
        progress(1, cancelled ? "Cancelled" : "Done")
        return Result(url: result, rowCounts: counts, cancelled: cancelled)
    }

    struct FileInfo { var exists = false; var size: Int?; var width: Int?; var height: Int?; var sha256: String? }

    static func fileInfo(_ url: URL) -> FileInfo {
        var info = FileInfo()
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return info }
        info.exists = true
        info.size = (attrs[.size] as? NSNumber)?.intValue
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            info.width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
            info.height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        }
        if let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
            info.sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        return info
    }

    static func readme(options: Options, counts: [String: Int], now: Date, tz: TimeZone, cancelled: Bool) -> String {
        var out = """
        # Worklog export

        Generated \(ts(now, tz)) from Worklog on this Mac. Time zone: \(tz.identifier).
        Range: \(ts(options.from, tz)) up to (not including) \(ts(options.to, tz)).
        \(options.redact ? "Window titles and URLs were replaced with \"[redacted]\".\n" : "")\(cancelled ? "\n**This export was cancelled part-way and is incomplete.**\n" : "")
        ## How the files link

        ```
        clients.csv ─< projects.csv ─< entries.csv ─< sessions.csv ─< segments.csv ─< samples.csv
                                                                          └─< screenshots.csv
        ```

        - A **sample** is one raw reading, taken once a minute: frontmost app, window title, idle time.
        - A **segment** is a run of consecutive samples with the same app and window.
        - A **session** is a stretch of work: activity joined across gaps shorter than the idle threshold.
        - A **timesheet entry** is one project's sessions for one local day (billable and non-billable apart).
          This is the unit that carries the customer note.

        Every file has an id in its first column; other files point to it with a column of the same
        name (`entry_id`, `session_id`, `segment_id`, `project_id`, `client_id`). `schema.json` lists
        every file and column with its type, meaning and the app field it comes from.

        ## Units and formats

        - Timestamps: ISO 8601 with UTC offset (`2026-12-04T14:35:00-05:00`). A separate `local_date` column gives the local day.
        - Durations: seconds (`duration_seconds`) and decimal hours (`duration_hours`).
        - An entry's duration is the sum of its sessions, so it is less than `end - start` when there were breaks.
        - Rounded totals use 6-minute steps. Rounding a day's total is not the same as adding up rounded entries.
        - CSV: UTF-8 with a byte-order mark (so Excel shows accents and dashes correctly; use `utf-8-sig` in Python),
          comma separated, fields containing commas, quotes or line breaks are quoted.

        ## Files

        | File | Rows | What it is |
        |---|---|---|

        """
        for t in ExportSchema.tables + (options.includeAll ? [ExportSchema.all] : []) {
            out += "| `\(t.file)` | \(counts[t.file] ?? 0) | \(t.description) |\n"
        }
        out += """
        | `settings.json` | | All settings, and where the data lives. |
        | `schema.json` | | Data dictionary for every file and column. |

        ## Things Worklog does not record

        - **File paths**: only window titles (and browser URLs when that option is on).
        - **Auto-assign rules**: a sample takes the project selected when it was taken (`rules.csv` describes this).
        - **Invoices**: only an invoiced flag per session, and payments.
        - **Edit history before change logging was added**: `edits.csv` has the edits in force, plus dated history from then on.
        - **Breaks**: not stored; `breaks_idle.csv` is derived from the samples.

        Screenshots are referenced by path\(options.copyScreenshots ? " and copied into `screenshots/`" : " only (not copied)"). `file_exists` is false for screenshots
        already removed by the retention setting.

        """
        return out.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.hasPrefix("        ") ? String($0.dropFirst(8)) : String($0) }.joined(separator: "\n")
    }
}
