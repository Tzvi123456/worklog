import Foundation
import Testing
@testable import WorklogCore

/// These tests write real files, so they run against a throwaway data folder. `Paths.root` is
/// read once per process, so the folder is chosen before anything touches it.
enum TestData {
    static let dir: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("worklog-tests-\(UUID().uuidString)", isDirectory: true)
        setenv("WORKLOG_DIR", url.path, 1)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        precondition(Paths.root.path == url.path, "Paths.root was read before the test folder was set")
        return url
    }()

    static let nastyTitle = "report, final \"v2\"\nsecond line — Acme"

    static func at(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    /// Wipes the folder and writes two days of samples plus settings.
    static func reset(mcp: Bool = true, readOnly: Bool = false, screenshots: Bool = false) {
        _ = dir
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] { try? fm.removeItem(at: dir.appendingPathComponent(name)) }
        Paths.ensureDirectories()
        var s = WorklogSettings()
        s.projects = [Project(id: "default", name: "Website", client: "Acme"), Project(id: "p2", name: "Internal", client: "")]
        s.mcpEnabled = mcp; s.mcpReadOnly = readOnly; s.mcpScreenshots = screenshots
        s.save()
        func add(_ day: Int, _ hour: Int, _ minutes: Range<Int>, app: String, name: String, win: String?, shot: Bool = false) {
            for m in minutes {
                let t = at(day, hour, m)
                let tz = TimeZone.current.secondsFromGMT(for: t)
                let sample = Sample(t: t, tz: tz, idle: 5, app: app, appName: name, win: win, proj: "default",
                                    shot: shot && m == minutes.lowerBound ? Timestamp.hhmm(t, tz: tz) + ".heic" : nil)
                LogWriter.append(sample, to: Paths.logFile(day: sample.day))
            }
        }
        add(1, 9, 0..<40, app: "com.microsoft.VSCode", name: "Code", win: "checkout.swift — shop", shot: true)
        add(1, 11, 0..<20, app: "com.apple.Safari", name: "Safari", win: nastyTitle)
        add(2, 14, 0..<5, app: "com.apple.Safari", name: "Safari", win: "Docs")
    }

    static func call(_ tool: String, _ args: JSONValue = [:]) -> (reply: AgentAPI.Reply, json: JSONValue) {
        let reply = AgentAPI.call(tool, args, now: at(2, 18, 0))
        let json = (try? JSONDecoder().decode(JSONValue.self, from: Data(reply.text.utf8))) ?? .null
        return (reply, json)
    }

    /// Minimal RFC 4180 reader, to prove the files parse back.
    static func parseCSV(_ url: URL) -> [[String]] {
        var text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        var rows: [[String]] = [], row: [String] = [], field = "", quoted = false
        let chars = Array(text.unicodeScalars)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if quoted {
                if c == "\"" { if i + 1 < chars.count, chars[i + 1] == "\"" { field.unicodeScalars.append(c); i += 1 } else { quoted = false } }
                else { field.unicodeScalars.append(c) }
            } else if c == "\"" { quoted = true }
            else if c == "," { row.append(field); field = "" }
            else if c == "\r" { }
            else if c == "\n" { row.append(field); rows.append(row); row = []; field = "" }
            else { field.unicodeScalars.append(c) }
            i += 1
        }
        return rows
    }

    static func table(_ dir: URL, _ file: String) -> [[String: String]] {
        let rows = parseCSV(dir.appendingPathComponent(file))
        guard let header = rows.first else { return [] }
        return rows.dropFirst().map { Dictionary(uniqueKeysWithValues: zip(header, $0)) }
    }
}

@Suite("Notes, export and agent access", .serialized)
struct FeatureTests {
    @Test func entriesGroupByDayAndProject() {
        TestData.reset()
        let state = WorklogState.load()
        let entries = SessionLoader.entries(from: TestData.at(1, 0, 0), to: TestData.at(3, 0, 0), state: state)
        #expect(entries.map(\.id) == ["2026-12-01_default_b", "2026-12-02_default_b"])
        #expect(entries[0].sessions.count == 2)
        #expect(Int(entries[0].seconds) == 60 * 60)   // 40 + 20 minutes, the gap between is not counted
        #expect(entries[0].checks == [.missingNote])
        #expect(entries[1].checks == [.missingNote, .under15Minutes])
    }

    @Test func toolNameCheck() {
        #expect(ToolNames.find(in: "Fixed a calendar conflict when holding dates.") == [])
        #expect(ToolNames.find(in: "Built the screens in Figma and tested in Safari.") == ["Safari", "Figma"])
        #expect(ToolNames.find(in: "Reviewed code and wrote notes.") == [])
        #expect(ToolNames.find(in: "Edited the page in VS Code.") == ["VS Code"])
        #expect(ToolNames.find(in: "Used Calendar to plan.") == ["Calendar"])
        #expect(ToolNames.find(in: "Synced with Acmeboard.", extra: ["Acmeboard"]) == ["Acmeboard"])
        #expect(ToolNames.find(in: "Synced with Acmeboard.", extra: ["Acmeboard"], ignoring: ["acmeboard"]) == [])
        #expect(ToolNames.find(in: ToolNames.scrub("Worked on checkout in Safari and Claude.")) == [])
        #expect(ToolNames.scrub("Worked on checkout in Safari and Claude.") == "Worked on checkout.")
        #expect(ToolNames.scrub("Signed in with the new account.") == "Signed in with the new account.")   // nothing removed, nothing changed
    }

    @Test func localDraftHasNoToolNames() {
        TestData.reset()
        let state = WorklogState.load()
        let entry = SessionLoader.entries(from: TestData.at(1, 0, 0), to: TestData.at(2, 0, 0), state: state)[0]
        let ev = NoteSuggester.evidence(for: entry, state: state, includeCommits: false)
        let draft = NoteSuggester.localDraft(ev, settings: state.settings)
        #expect(draft.contains("checkout.swift"))
        #expect(ToolNames.find(in: draft, extra: ev.appNames) == [])
        #expect(TimesheetStore.load().notes.isEmpty)   // drafting saves nothing
    }

    @Test func onDeviceDraftInputAndCleanup() throws {
        TestData.reset()
        let state = WorklogState.load()
        let entry = SessionLoader.entries(from: TestData.at(1, 0, 0), to: TestData.at(2, 0, 0), state: state)[0]
        let ev = NoteSuggester.evidence(for: entry, state: state, includeCommits: false)
        let prompt = try #require(NoteSuggester.onDevicePrompt(ev))
        #expect(prompt.contains("checkout.swift"))
        #expect(ToolNames.find(in: prompt, extra: ev.appNames) == [])
        #expect(NoteSuggester.onDevicePrompt(NoteEvidence()) == nil)   // nothing to write from

        let settings = WorklogSettings()
        #expect(settings.onDeviceNotes)   // on by default: it never leaves the Mac
        #expect(NoteSuggester.cleanDraft("Note: \"Fixed the checkout page in Safari\"\n", appNames: ["Safari"], settings: settings)
                == "Fixed the checkout page.")
        #expect(NoteSuggester.cleanDraft("Updated the vendor list.", appNames: [], settings: settings) == "Updated the vendor list.")
        #expect(NoteSuggester.isUsable("Worked on the checkout page.", prompt: prompt))
        #expect(!NoteSuggester.isUsable("Worked on the spring catalogue draft.", prompt: prompt))   // echoed an example
        #expect(!NoteSuggester.isUsable("", prompt: prompt))
    }

    @Test func existingDataStillLoads() throws {
        // A file written by the previous version: no timesheet.json, no new settings keys.
        let old = #"{"edits":{"1794298727":{"deleted":true}},"manual":[],"payments":[],"splits":[]}"#
        let entries = try #require({ () -> Entries? in
            let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
            return try? d.decode(Entries.self, from: Data(old.utf8))
        }())
        #expect(entries.edits["1794298727"]?.deleted == true)
        let settings = try #require(JSONValue.object(["idleThresholdMinutes": 10]).decode(WorklogSettings.self))
        #expect(settings.mcpEnabled == false && settings.mcpScreenshots == false && settings.llmNotesEnabled == false)
        #expect(settings.onDeviceNotes)
    }

    @Test func timesheetCSV() {
        TestData.reset()
        var state = WorklogState.load()
        state.timesheet.setNote("2026-12-01_default_b") { $0.customerNote = "Built checkout, \"phase 1\"."; $0.internalNote = "secret" }
        let entries = SessionLoader.entries(from: TestData.at(1, 0, 0), to: TestData.at(3, 0, 0), state: state)
        let csv = SimpleCSV.timesheet(entries, settings: state.settings)
        let url = TestData.dir.appendingPathComponent("t.csv")
        try? Data(csv.utf8).write(to: url)
        let rows = TestData.parseCSV(url)
        #expect(rows[0] == SimpleCSV.timesheetHeader)
        #expect(rows.count == 3)
        #expect(rows[1][0] == "12/01/2026" && rows[1][1] == "Acme" && rows[1][5] == "1:00" && rows[1][6] == "1.00")
        #expect(rows[1][9] == "Built checkout, \"phase 1\".")
        #expect(!csv.contains("secret"))
        #expect(rows[2][10] == "No customer note; Under 15 min")
    }

    /// Fails when a model gains a stored field that the export's data dictionary doesn't account for.
    @Test func everyModelFieldIsInTheSchema() {
        let models: [(String, Any)] = [
            ("Sample", Sample(t: Date(), idle: 0)), ("SessionEdit", SessionEdit()),
            ("ManualEntry", ManualEntry(start: Date(), end: Date(), title: "", projectID: "")),
            ("Payment", Payment(date: Date(), amount: 0)), ("Entries", Entries()), ("Project", Project(name: "")),
            ("WorklogSettings", WorklogSettings()), ("EntryNote", EntryNote()),
            ("TimesheetStore", TimesheetStore()), ("ChangeRecord", ChangeRecord(source: "", tool: "", changes: [])),
            ("FieldChange", FieldChange(file: .entries, path: [], before: nil, after: nil)),
        ]
        let covered = ExportSchema.coveredFields
        var missing: [String] = []
        for (name, value) in models {
            for child in Mirror(reflecting: value).children {
                guard let label = child.label else { continue }
                if !covered.contains("\(name).\(label)") { missing.append("\(name).\(label)") }
            }
        }
        #expect(missing.isEmpty, "Fields missing from ExportSchema (add them to a column's sources): \(missing)")
        // And nothing in the schema points at a field that no longer exists.
        let real = Set(models.flatMap { name, value in Mirror(reflecting: value).children.compactMap { $0.label.map { "\(name).\($0)" } } })
        #expect(covered.subtracting(real).isEmpty, "Schema names fields that don't exist: \(covered.subtracting(real).sorted())")
    }

    @Test func exportEverythingLinksAndQuoting() throws {
        TestData.reset()
        let shotDir = Paths.screenshotDir(day: "2026-12-01")
        try FileManager.default.createDirectory(at: shotDir, withIntermediateDirectories: true)
        try Data("not really an image".utf8).write(to: shotDir.appendingPathComponent("0900.heic"))
        _ = TestData.call("set_customer_note", ["entry_id": "2026-12-01_default_b", "note": "Built the checkout flow."])

        var options = FullExport.Options(from: TestData.at(1, 0, 0), to: TestData.at(3, 0, 0))
        options.copyScreenshots = true
        let out = TestData.dir.appendingPathComponent("out", isDirectory: true)
        let result = try FullExport.run(options: options, into: out)
        let dir = result.url

        // Every file in the schema exists, with exactly the documented header and full-width rows.
        let schema = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: dir.appendingPathComponent("schema.json")))
        let tables = try #require(schema["tables"]?.arrayValue)
        #expect(tables.count == ExportSchema.tables.count + 1)
        for t in tables {
            let file = try #require(t["file"]?.stringValue)
            let rows = TestData.parseCSV(dir.appendingPathComponent(file))
            let header = try #require(t["columns"]?.arrayValue).compactMap { $0["name"]?.stringValue }
            #expect(rows.first == header, "\(file) header")
            #expect(rows.allSatisfy { $0.count == header.count }, "\(file) has a ragged row")
        }
        for name in ["README.md", "settings.json"] { #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path)) }

        let entries = TestData.table(dir, "entries.csv"), sessions = TestData.table(dir, "sessions.csv")
        let segments = TestData.table(dir, "segments.csv"), samples = TestData.table(dir, "samples.csv")
        let shots = TestData.table(dir, "screenshots.csv"), projects = TestData.table(dir, "projects.csv")
        #expect(entries.count == 2 && sessions.count == 3 && samples.count == 65)
        #expect(entries[0]["customer_note"] == "Built the checkout flow." && entries[0]["check_missing_note"] == "false")
        #expect(entries[1]["check_under_15_min"] == "true")
        #expect(entries[0]["duration_seconds"] == "3600" && entries[0]["duration_hours"] == "1.0000")
        #expect(entries[0]["start"]?.count == 25)   // ISO 8601 with offset

        // Ids link across files.
        let entryIDs = Set(entries.compactMap { $0["entry_id"] }), sessionIDs = Set(sessions.compactMap { $0["session_id"] })
        let segmentIDs = Set(segments.compactMap { $0["segment_id"] }), projectIDs = Set(projects.compactMap { $0["project_id"] })
        #expect(sessions.allSatisfy { entryIDs.contains($0["entry_id"] ?? "") && projectIDs.contains($0["project_id"] ?? "") })
        #expect(segments.allSatisfy { sessionIDs.contains($0["session_id"] ?? "") && entryIDs.contains($0["entry_id"] ?? "") })
        #expect(samples.allSatisfy { segmentIDs.contains($0["segment_id"] ?? "") })
        #expect(Set(segments.compactMap { $0["segment_id"] }).count == segments.count)

        // The awkward title survives intact.
        #expect(segments.contains { $0["window_title"] == TestData.nastyTitle })

        // Screenshot row points at a real file, with size, hash and the copied path.
        #expect(shots.count == 1)
        #expect(shots[0]["file_exists"] == "true" && shots[0]["file_size_bytes"] == "19" && shots[0]["sha256"]?.count == 64)
        #expect(FileManager.default.fileExists(atPath: shots[0]["absolute_path"] ?? ""))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(shots[0]["relative_path"] ?? "x").path))
        #expect(segmentIDs.contains(shots[0]["segment_id"] ?? ""))

        // The MCP change shows up in the edit history.
        #expect(TestData.table(dir, "edits.csv").contains { $0["source"] == "mcp" && $0["tool"] == "set_customer_note" })

        // Redaction and a missing screenshot.
        try FileManager.default.removeItem(at: shotDir.appendingPathComponent("0900.heic"))
        options.redact = true; options.copyScreenshots = false
        let redacted = try FullExport.run(options: options, into: out).url
        #expect(TestData.table(redacted, "segments.csv").allSatisfy { $0["window_title"] == "[redacted]" })
        #expect(TestData.table(redacted, "screenshots.csv")[0]["file_exists"] == "false")
        let everything = try String(contentsOf: redacted.appendingPathComponent("all.csv"), encoding: .utf8)
            + (try String(contentsOf: redacted.appendingPathComponent("sessions.csv"), encoding: .utf8))
        #expect(!everything.contains("checkout.swift") && !everything.contains("second line"))
    }

    @Test func agentDryRunWriteAndUndo() {
        TestData.reset()
        let id = "2026-12-01_default_b"
        #expect(TestData.call("find_issues", ["from": "2026-12-01", "to": "2026-12-02"]).json["count"]?.intValue == 3)
        #expect(TestData.call("list_entries", ["from": "2026-12-01", "to": "2026-12-02", "missing_note": true]).json["count"]?.intValue == 2)

        let dry = TestData.call("set_customer_note", ["entry_id": .string(id), "note": "Built the checkout flow.", "dry_run": true])
        #expect(dry.json["saved"]?.boolValue == false)
        #expect(dry.json["changes"]?.arrayValue?.first?["after"]?.stringValue == "Built the checkout flow.")
        #expect(TimesheetStore.load().notes.isEmpty)
        #expect(ChangeLog.readAll().isEmpty)

        let real = TestData.call("set_customer_note", ["entry_id": .string(id), "note": "Built the checkout flow."])
        #expect(real.json["saved"]?.boolValue == true)
        #expect(TimesheetStore.load().notes[id]?.customerNote == "Built the checkout flow.")
        let log = ChangeLog.readAll()
        #expect(log.count == 1 && log[0].source == "mcp" && log[0].tool == "set_customer_note")
        #expect(log[0].changes.first?.before == nil && log[0].changes.first?.after == .string("Built the checkout flow."))

        let warned = TestData.call("set_customer_note", ["entry_id": .string(id), "note": "Tested in Safari.", "dry_run": true])
        #expect(warned.json["warning"]?.stringValue?.contains("Safari") == true)

        let undone = TestData.call("undo")
        #expect(undone.json["saved"]?.boolValue == true && undone.json["reverted_change_id"]?.stringValue == log[0].id)
        #expect(TimesheetStore.load().notes.isEmpty)
        #expect(TestData.call("undo").reply.isError)   // nothing left to undo
    }

    @Test func agentGates() {
        TestData.reset(mcp: false)
        #expect(TestData.call("list_entries").reply.isError)

        TestData.reset(readOnly: true)
        #expect(!TestData.call("list_entries", ["from": "2026-12-01"]).reply.isError)
        for tool in AgentAPI.tools where tool.write {
            #expect(TestData.call(tool.name, ["entry_id": "2026-12-01_default_b", "note": "x", "minutes": 5]).reply.isError, "\(tool.name) ran in read-only mode")
        }
        #expect(WorklogState.load() == { TestData.reset(readOnly: true); return WorklogState.load() }())
        #expect(TestData.call("get_screenshot", ["screenshot_id": "shot-2026-12-01-0900"]).reply.isError)
        #expect(TestData.call("get_entry", ["entry_id": "2026-12-01_default_b"]).json["screenshots"]?.stringValue != nil)
    }

    @Test func invoicedEntriesNeedOverride() {
        TestData.reset()
        let id = "2026-12-01_default_b"
        #expect(TestData.call("update_entry", ["entry_id": .string(id), "invoiced": true]).json["saved"]?.boolValue == true)
        let blocked = TestData.call("set_customer_note", ["entry_id": .string(id), "note": "Changed."])
        #expect(blocked.reply.isError && blocked.reply.text.contains("override_invoiced"))
        #expect(TimesheetStore.load().notes.isEmpty)
        let forced = TestData.call("set_customer_note", ["entry_id": .string(id), "note": "Changed.", "override_invoiced": true])
        #expect(forced.json["saved"]?.boolValue == true)
    }

    @Test func splitMergeReassignAndManual() {
        TestData.reset()
        let id = "2026-12-01_default_b"
        _ = TestData.call("set_customer_note", ["entry_id": .string(id), "note": "Morning work."])
        let sessions = TestData.call("get_entry", ["entry_id": .string(id)]).json["sessions"]?.arrayValue ?? []
        #expect(sessions.count == 2)
        let second = sessions[1]["session_id"]?.stringValue ?? ""

        let split = TestData.call("split_entry", ["entry_id": .string(id), "session_ids": [.string(second)]])
        let newID = split.json["new_entry_id"]?.stringValue ?? ""
        #expect(newID == id + "_2")
        #expect(split.json["entries_after"]?.arrayValue?.count == 2)
        #expect(TestData.call("get_entry", ["entry_id": .string(newID)]).json["duration_seconds"]?.intValue == 20 * 60)

        // Cutting inside a session by time.
        let cut = TestData.call("split_entry", ["entry_id": .string(id), "at": "2026-12-01 09:30"])
        #expect(cut.json["entries_after"]?.arrayValue?.count == 3)
        #expect(TestData.call("get_entry", ["entry_id": .string(id)]).json["duration_seconds"]?.intValue == 30 * 60 + 5)   // starts at the first input, 5 s before 9:00

        let moved = TestData.call("reassign_segments", ["session_ids": [.string(second)], "project_id": "p2"])
        #expect(moved.json["entries_after"]?.arrayValue?.contains { $0["entry_id"]?.stringValue == "2026-12-01_p2_b" } == true)

        let merged = TestData.call("merge_entries", ["entry_ids": [.string(id), "2026-12-01_p2_b", .string(id + "_3")]])
        #expect(merged.json["entries_after"]?.arrayValue?.count == 1)
        #expect(merged.json["entries_after"]?.arrayValue?.first?["duration_seconds"]?.intValue == 60 * 60)
        #expect(TimesheetStore.load().notes[id]?.customerNote == "Morning work.")

        let manual = TestData.call("create_manual_entry", ["start": "2026-12-02 16:00", "end": "2026-12-02 16:30", "title": "Call", "customer_note": "Planning call."])
        #expect(manual.json["entry_id"]?.stringValue == "2026-12-02_default_b")
        #expect(manual.json["entries_after"]?.arrayValue?.first?["duration_seconds"]?.intValue == 35 * 60)
        _ = TestData.call("undo")
        #expect(Entries.load().manual.isEmpty && TimesheetStore.load().notes["2026-12-02_default_b"] == nil)

        #expect(TestData.call("pause_tracking", ["minutes": 30]).json["paused"]?.boolValue == true)
        #expect(WorklogSettings.load().pausedUntil != nil)
        #expect(TestData.call("start_tracking").json["paused"]?.boolValue == false)
    }

    /// The app saves from an in-memory copy; a change an agent made meanwhile must survive.
    @Test func appSaveKeepsConcurrentAgentChange() {
        TestData.reset()
        let loadedByApp = WorklogState.load()
        _ = TestData.call("set_customer_note", ["entry_id": "2026-12-01_default_b", "note": "From the agent."])
        var edited = loadedByApp
        edited.timesheet.setNote("2026-12-02_default_b") { $0.customerNote = "From the app." }
        let saved = Store.commit(.timesheet, old: loadedByApp, new: edited, log: true)
        #expect(saved.timesheet.notes.count == 2)
        #expect(TimesheetStore.load().notes["2026-12-01_default_b"]?.customerNote == "From the agent.")
        #expect(TimesheetStore.load().notes["2026-12-02_default_b"]?.customerNote == "From the app.")
        #expect(ChangeLog.readAll().map(\.source) == ["mcp", "app"])
    }

    /// time_zone moves the day boundary for one call; nothing is counted twice or lost.
    @Test func timeZoneOption() {
        TestData.reset()
        let local = TestData.call("list_entries", ["from": "2026-12-01", "to": "2026-12-02"])
        #expect(local.json["time_zone"]?.stringValue == TimeZone.current.identifier)
        let localDays = Set(local.json["entries"]?.arrayValue?.compactMap { $0["date"]?.stringValue } ?? [])
        #expect(localDays == Set(["2026-12-01", "2026-12-02"]))
        // The same names as the export columns.
        #expect(local.json["entries"]?.arrayValue?.first?["local_date"]?.stringValue == "2026-12-01")
        #expect(local.json["entries"]?.arrayValue?.first?["check_missing_note"]?.boolValue == true)
        #expect(local.json["entries"]?.arrayValue?.first?["check_under_15_min"]?.boolValue == false)

        // A zone at least 12 hours away, so the same work lands on other dates.
        let offset = TimeZone.current.secondsFromGMT(for: TestData.at(1, 9, 0))
        let far = offset <= 0 ? "Pacific/Kiritimati" : "Pacific/Pago_Pago"   // UTC+14, UTC-11
        let shifted = TestData.call("list_entries", ["from": "2026-11-29", "to": "2026-12-04", "time_zone": .string(far)])
        #expect(shifted.json["time_zone"]?.stringValue == far)
        let shiftedDays = Set(shifted.json["entries"]?.arrayValue?.compactMap { $0["date"]?.stringValue } ?? [])
        #expect(!shiftedDays.isEmpty && shiftedDays != localDays)
        let seconds = (shifted.json["entries"]?.arrayValue ?? []).reduce(0) { $0 + ($1["duration_seconds"]?.intValue ?? 0) }
        #expect(seconds == 65 * 60)

        // Notes are found by the entry id of the zone that was asked for.
        let id = shifted.json["entries"]?.arrayValue?.first?["entry_id"]?.stringValue ?? ""
        let noted = TestData.call("set_customer_note", ["entry_id": .string(id), "note": "Built the checkout flow.", "time_zone": .string(far)])
        #expect(noted.json["saved"]?.boolValue == true)
        #expect(TimesheetStore.load().notes[id]?.customerNote == "Built the checkout flow.")
        #expect(TestData.call("get_entry", ["entry_id": .string(id), "time_zone": .string(far)]).json["customer_note"]?.stringValue == "Built the checkout flow.")

        // An unknown zone is refused; so is time_zone on a tool that changes sessions.
        #expect(TestData.call("list_entries", ["time_zone": "Mars/Olympus"]).reply.isError)
        let refused = TestData.call("split_entry", ["entry_id": .string(id), "at": "2026-12-01 09:30", "time_zone": .string(far)])
        #expect(refused.reply.isError && refused.reply.text.contains("time_zone"))
        #expect(TimesheetStore.load().groups.isEmpty)
        // get_status always reports this Mac's own zone.
        #expect(TestData.call("get_status", ["time_zone": .string(far)]).json["time_zone"]?.stringValue == TimeZone.current.identifier)
    }

    /// Samples recorded while the Mac was in another zone sit in the neighbouring day's log file.
    @Test func segmentsRecordedInAnotherZoneAreFound() {
        TestData.reset()
        let t = TestData.at(2, 12, 0)
        let offset = TimeZone.current.secondsFromGMT(for: t)
        let away = offset <= 0 ? offset + 14 * 3600 : offset - 14 * 3600
        let sample = Sample(t: t, tz: away, idle: 5, app: "com.apple.Safari", appName: "Safari", win: "Recorded elsewhere", proj: "default")
        #expect(sample.day != "2026-12-02")
        LogWriter.append(sample, to: Paths.logFile(day: sample.day))
        let segments = TestData.call("list_segments", ["from": "2026-12-02", "to": "2026-12-02"]).json["segments"]?.arrayValue ?? []
        #expect(segments.contains { $0["window_title"]?.stringValue == "Recorded elsewhere" })
    }

    @Test func changeHistoryAndAppend() {
        TestData.reset()
        let id = "2026-12-01_default_b"
        #expect(TestData.call("get_entry", ["entry_id": .string(id)]).json["customer_note_last_change"] == JSONValue.null)
        _ = TestData.call("set_customer_note", ["entry_id": .string(id), "note": "From the agent."])
        #expect(TestData.call("get_entry", ["entry_id": .string(id)]).json["customer_note_last_change"]?["source"]?.stringValue == "mcp")

        // Then typed over by hand in the app.
        let loaded = WorklogState.load()
        var edited = loaded
        edited.timesheet.setNote(id) { $0.customerNote = "By hand." }
        _ = Store.commit(.timesheet, old: loaded, new: edited, log: true)
        #expect(TestData.call("get_entry", ["entry_id": .string(id)]).json["customer_note_last_change"]?["source"]?.stringValue == "app")

        let history = TestData.call("list_changes", ["entry_id": .string(id)])
        #expect(history.json["total"]?.intValue == 2)
        #expect(history.json["changes"]?.arrayValue?.first?["source"]?.stringValue == "app")   // newest first
        #expect(history.json["changes"]?.arrayValue?.first?["changes"]?.arrayValue?.first?["after"]?.stringValue == "By hand.")
        #expect(TestData.call("list_changes", ["source": "mcp"]).json["total"]?.intValue == 1)
        #expect(TestData.call("list_changes", ["entry_id": "nonsense"]).reply.isError)

        // append adds a line to the private note, once.
        _ = TestData.call("set_internal_note", ["entry_id": .string(id), "note": "First line.", "append": true])
        _ = TestData.call("set_internal_note", ["entry_id": .string(id), "note": "Second line.", "append": true])
        let again = TestData.call("set_internal_note", ["entry_id": .string(id), "note": "Second line.", "append": true])
        #expect(again.json["saved"]?.boolValue == false)
        #expect(TimesheetStore.load().notes[id]?.internalNote == "First line.\nSecond line.")
        _ = TestData.call("set_internal_note", ["entry_id": .string(id), "note": "Replaced."])
        #expect(TimesheetStore.load().notes[id]?.internalNote == "Replaced.")
        #expect(TimesheetStore.load().notes[id]?.customerNote == "By hand.")
    }

    /// Time recorded before a job was chosen is shown but counted nowhere until it is given a job.
    @Test func timeWithNoJobIsHeldUntilAssigned() {
        TestData.reset()
        for minute in 0..<10 {
            let t = TestData.at(2, 16, minute)
            let tz = TimeZone.current.secondsFromGMT(for: t)
            let sample = Sample(t: t, tz: tz, idle: 5, app: "com.apple.Safari", appName: "Safari", win: "acme-shop — Orders",
                                proj: Project.unassignedID)
            LogWriter.append(sample, to: Paths.logFile(day: sample.day))
        }
        let from = TestData.at(2, 0, 0), to = TestData.at(3, 0, 0)
        var state = WorklogState.load()
        let held = SessionLoader.sessions(from: from, to: to, settings: state.settings, entries: state.entries).filter(\.unassigned)
        #expect(held.count == 1)
        #expect(held.first?.counted == false)
        #expect(held.first.map { Int($0.duration) } == 600)
        let before = SessionLoader.entries(from: from, to: to, state: state)
        #expect(before.count == 1)
        #expect(before.first.map { Int($0.seconds) } == 300)

        // Agents see it as waiting, with the job its window titles point to.
        state.settings.projects[1].keywords = ["acme-shop"]
        state.settings.save()
        let listed = TestData.call("list_unassigned", ["from": "2026-12-02", "to": "2026-12-02"])
        #expect(listed.json["count"]?.intValue == 1)
        #expect(listed.json["duration_seconds"]?.intValue == 600)
        #expect(listed.json["sessions"]?.arrayValue?.first?["suggested_project_id"]?.stringValue == "p2")
        #expect(TestData.call("get_status").json["awaiting_job"]?.boolValue == false)

        // Giving it a job makes it count.
        if let session = held.first {
            state.entries.setProject(session, "p2")
            state.entries.save()
        }
        let after = SessionLoader.entries(from: from, to: to, state: WorklogState.load())
        #expect(after.contains { $0.projectID == "p2" && Int($0.seconds) == 600 })

        // An agent can switch the current job; an unknown one is refused.
        #expect(TestData.call("set_current_project", ["project_id": "p2"]).json["current_project_id"]?.stringValue == "p2")
        #expect(WorklogSettings.load().currentProjectID == "p2")
        #expect(TestData.call("set_current_project", ["project_id": "nope"]).reply.isError)
    }

    @Test func jobSuggestionsAndTheBreakRule() {
        let web = Project(id: "web", name: "Website", client: "Acme", repoPath: "/Users/me/Code/acme-shop")
        let app = Project(id: "app", name: "App", client: "Bolt", keywords: ["Bolt Admin", "x"])
        #expect(web.matchTerms == ["acme-shop"])
        #expect(app.matchTerms == ["bolt admin"])   // a one-letter word is ignored

        let start = TestData.at(3, 10, 0)
        func sample(_ minute: Int, _ win: String, idle: Int = 5) -> Sample {
            Sample(t: start.addingTimeInterval(Double(minute) * 60), idle: idle, appName: "Code", win: win)
        }
        var mostlyWeb: [Sample] = []
        for minute in 0..<6 { mostlyWeb.append(sample(minute, "cart.swift — acme-shop")) }
        for minute in 6..<8 { mostlyWeb.append(sample(minute, "Bolt Admin – Users")) }
        let guess = ProjectMatcher.suggest(samples: mostlyWeb, projects: [web, app])
        #expect(guess?.projectID == "web")
        #expect(guess?.matches == 6)
        #expect(guess?.total == 8)
        #expect(ProjectMatcher.suggest(samples: [sample(0, "Inbox")], projects: [web, app]) == nil)
        // Minutes with no keyboard or mouse input don't count.
        #expect(ProjectMatcher.suggest(samples: [sample(0, "acme-shop", idle: 300)], projects: [web, app]) == nil)

        var settings = WorklogSettings()
        settings.projects = [web, app]
        settings.defaultProjectID = "web"
        settings.currentProjectID = "web"
        let longAgo = start.addingTimeInterval(-45 * 60), justNow = start.addingTimeInterval(-5 * 60)
        #expect(JobGate.shouldAsk(settings: settings, lastActivity: longAgo, hasHistory: true, now: start, idle: 3))
        #expect(!JobGate.shouldAsk(settings: settings, lastActivity: justNow, hasHistory: true, now: start, idle: 3))
        #expect(!JobGate.shouldAsk(settings: settings, lastActivity: longAgo, hasHistory: true, now: start, idle: 200))   // not back yet
        settings.currentProjectID = Project.unassignedID
        #expect(!JobGate.shouldAsk(settings: settings, lastActivity: nil, hasHistory: true, now: start, idle: 3))   // already waiting
        settings.normalize()
        #expect(settings.currentProjectID == Project.unassignedID)   // waiting survives a reload
        settings.projects[1].archived = true
        settings.normalize()
        #expect(settings.currentProjectID == "web")   // with one job there is nothing to ask
    }

    /// "Not working": recorded, counted nowhere, and movable to a project afterwards. A personal
    /// project is counted but never billed.
    @Test func notWorkingAndPersonalProjects() {
        TestData.reset()
        for minute in 0..<10 {
            let t = TestData.at(2, 16, minute)
            let sample = Sample(t: t, tz: TimeZone.current.secondsFromGMT(for: t), idle: 5, app: "com.apple.Safari",
                                appName: "Safari", proj: Project.offID)
            LogWriter.append(sample, to: Paths.logFile(day: sample.day))
        }
        let from = TestData.at(2, 0, 0), to = TestData.at(3, 0, 0)
        var state = WorklogState.load()
        let off = SessionLoader.sessions(from: from, to: to, settings: state.settings, entries: state.entries).filter(\.off)
        #expect(off.count == 1)
        #expect(off.first?.counted == false)
        #expect(SessionLoader.entries(from: from, to: to, state: state).allSatisfy { $0.projectID != Project.offID })
        #expect(TestData.call("list_unassigned", ["from": "2026-12-02", "to": "2026-12-02"]).json["count"]?.intValue == 0)

        // It turns out it was work after all: moving it to a project makes it count.
        if let session = off.first {
            state.entries.setProject(session, "p2")
            state.entries.save()
        }
        #expect(SessionLoader.entries(from: from, to: to, state: WorklogState.load()).contains { $0.projectID == "p2" && Int($0.seconds) == 600 })

        // "Internal" becomes a personal project: its time is still there, but not billable.
        state = WorklogState.load()
        state.settings.projects[1].paid = false
        state.settings.save()
        let personal = SessionLoader.sessions(from: from, to: to, settings: state.settings, entries: state.entries).filter { $0.projectID == "p2" }
        #expect(!personal.isEmpty && personal.allSatisfy { $0.counted && !$0.billable })
        let paid = SessionLoader.sessions(from: from, to: to, settings: state.settings, entries: state.entries).filter { $0.projectID == "default" }
        #expect(!paid.isEmpty && paid.allSatisfy(\.billable))
        let reloaded = try? JSONDecoder().decode(Project.self, from: JSONEncoder().encode(state.settings.projects[1]))
        #expect(reloaded?.paid == false)

        // An agent can see that the user is not working.
        state.settings.currentProjectID = Project.offID
        state.settings.save()
        #expect(TestData.call("get_status").json["not_working"]?.boolValue == true)
        #expect(TestData.call("get_status").json["current_project"]?.stringValue == "Not working")
    }

    /// With one project Worklog normally has nothing to ask, but coming back from "not working"
    /// always asks, so work is never left out because nobody switched back.
    @Test func comingBackFromNotWorkingAlwaysAsks() {
        var settings = WorklogSettings()
        settings.projects = [Project(id: "web", name: "Website")]
        settings.defaultProjectID = "web"
        settings.currentProjectID = "web"
        let now = TestData.at(3, 10, 0), longAgo = now.addingTimeInterval(-45 * 60)
        func asks() -> Bool { JobGate.shouldAsk(settings: settings, lastActivity: longAgo, hasHistory: true, now: now, idle: 2) }
        #expect(!settings.asksWhichProject && !asks())          // one project: nothing to ask

        settings.askWithOneProject = true
        #expect(asks())                                          // unless the user wants to be asked
        settings.askWithOneProject = false

        settings.currentProjectID = Project.offID
        settings.normalize()
        #expect(settings.currentProjectID == Project.offID)      // "not working" survives a reload
        #expect(asks())                                          // and coming back from it asks

        settings.lastJobID = Project.offID                       // the question is on screen
        settings.currentProjectID = Project.unassignedID
        settings.normalize()
        #expect(settings.currentProjectID == Project.unassignedID)

        settings.currentProjectID = "web"                        // answered: back to work
        settings.lastJobID = "web"
        #expect(!settings.asksWhichProject && !asks())
    }

    /// A new installation starts with nothing of anyone's in it, and with everything that reads
    /// more than "active in which app" turned off or waiting for a permission.
    @Test func aFreshInstallIsNeutral() {
        let settings = WorklogSettings()
        #expect(settings.projects.count == 1)
        #expect(settings.projects[0].client.isEmpty)
        #expect(settings.projects[0].repoPath == nil && settings.projects[0].keywords.isEmpty)
        #expect(settings.userName.isEmpty && settings.defaultRate == 0)
        #expect(!settings.screenshotsEnabled && !settings.captureBrowserTabs)
        #expect(!settings.mcpEnabled && !settings.llmNotesEnabled)
        #expect(!settings.onboardingDone && !settings.isPaused())
        #expect(WorklogInfo.version.split(separator: ".").count == 3)
        #expect(!WorklogInfo.bundleID.isEmpty)
    }

    /// The app's quick check: ask at once on coming back, wait for input while away, and
    /// otherwise look again shortly before a break could be long enough to count.
    @Test func comingBackIsNoticedAtOnce() throws {
        var settings = WorklogSettings()
        settings.projects = [Project(id: "web", name: "Website"), Project(id: "app", name: "App")]
        settings.defaultProjectID = "web"
        settings.currentProjectID = "web"
        let now = TestData.at(3, 10, 0)
        let longAgo = now.addingTimeInterval(-45 * 60), justNow = now.addingTimeInterval(-20)
        func step(_ last: Date, idle: Int) -> JobGate.ReturnStep {
            JobGate.returnStep(settings: settings, lastActivity: last, hasHistory: true, now: now, idle: idle)
        }
        #expect(step(longAgo, idle: 2) == .ask)                 // first input after a 45-minute break
        #expect(step(longAgo, idle: 2700) == .waitForInput)     // still away
        #expect(step(justNow, idle: 20) == .checkAgain(after: Double(settings.askAfterMinutes) * 60 - 90))

        // Saying which project it is counts as activity. Until the recorder's next sample the log
        // still ends with the old break, but answering doesn't bring the question back, however
        // long the question had been waiting.
        settings.projectChosenAt = now.addingTimeInterval(-5)
        #expect(step(longAgo, idle: 2) == .checkAgain(after: 30 * 60 - 90))
        #expect(!JobGate.shouldAsk(settings: settings, lastActivity: longAgo, hasHistory: true, now: now, idle: 2))
        #expect(!JobGate.shouldAsk(settings: settings, lastActivity: nil, hasHistory: true, now: now, idle: 2))   // nothing logged for days
        let reloaded = try JSONDecoder().decode(WorklogSettings.self, from: JSONEncoder().encode(settings))
        #expect(reloaded.projectChosenAt == settings.projectChosenAt)   // it is saved, so the recorder sees it too
        settings.projectChosenAt = now.addingTimeInterval(2)   // answered while a sample was being taken
        #expect(!JobGate.shouldAsk(settings: settings, lastActivity: longAgo, hasHistory: true, now: now, idle: 2))
        // A real break after that is asked about as usual.
        settings.projectChosenAt = now.addingTimeInterval(-31 * 60)
        #expect(step(longAgo, idle: 2) == .ask)
        settings.projectChosenAt = nil
        settings.askAfterMinutes = 60
        #expect(step(longAgo, idle: 2) == .checkAgain(after: 60 * 60 - 90))   // 45 minutes is not a break now
        settings.askAfterMinutes = 30
        settings.currentProjectID = Project.unassignedID
        #expect(step(longAgo, idle: 2) == .nothing)             // already waiting for an answer
        settings.currentProjectID = "web"
        settings.pausedIndefinitely = true
        #expect(step(longAgo, idle: 2) == .nothing)             // paused
        settings.pausedIndefinitely = false
        settings.projects[1].archived = true
        #expect(step(longAgo, idle: 2) == .nothing)             // one project: nothing to ask
    }

    @Test func agentInvoicingAndPayments() {
        TestData.reset()
        let range: JSONValue = ["from": "2026-12-01", "to": "2026-12-02"]
        func merged(_ extra: [String: JSONValue]) -> JSONValue { .object(range.objectValue!.merging(extra) { _, b in b }) }

        let dry = TestData.call("set_invoiced", merged(["invoiced": true, "dry_run": true]))
        #expect(dry.json["saved"]?.boolValue == false && dry.json["entries"]?.arrayValue?.count == 2, "\(dry.reply.text)")
        #expect(SessionLoader.entries(from: TestData.at(1, 0, 0), to: TestData.at(3, 0, 0), state: .load()).allSatisfy { $0.invoiced == .no })

        let marked = TestData.call("set_invoiced", merged(["invoiced": true]))
        #expect(marked.json["saved"]?.boolValue == true)
        #expect(SessionLoader.entries(from: TestData.at(1, 0, 0), to: TestData.at(3, 0, 0), state: .load()).allSatisfy { $0.invoiced == .yes })
        #expect(TestData.call("set_invoiced", merged(["invoiced": true])).json["saved"]?.boolValue == false)   // already done

        // Taking invoiced work back needs the same override as any other change to it.
        let blocked = TestData.call("set_invoiced", ["entry_ids": ["2026-12-01_default_b"], "invoiced": false])
        #expect(blocked.reply.isError && blocked.reply.text.contains("override_invoiced"))
        let unmarked = TestData.call("set_invoiced", ["entry_ids": ["2026-12-01_default_b"], "invoiced": false, "override_invoiced": true])
        #expect(unmarked.json["saved"]?.boolValue == true)
        #expect(TestData.call("undo").json["saved"]?.boolValue == true)
        #expect(SessionLoader.entries(from: TestData.at(1, 0, 0), to: TestData.at(2, 0, 0), state: .load()).first?.invoiced == .yes)

        // Non-billable time is never marked invoiced.
        _ = TestData.call("undo")
        _ = TestData.call("update_entry", ["entry_id": "2026-12-02_default_b", "billable": false])
        let skipped = TestData.call("set_invoiced", merged(["invoiced": true]))
        #expect(skipped.json["skipped_not_billable"]?.arrayValue?.first?.stringValue == "2026-12-02_default_n")

        #expect(TestData.call("record_payment", ["amount": 0]).reply.isError)
        #expect(TestData.call("record_payment", ["amount": 250, "client": "Nobody"]).reply.isError)
        let paid = TestData.call("record_payment", ["amount": 1250.5, "date": "2026-12-02", "client": "Acme", "note": "Invoice 12"])
        #expect(paid.json["saved"]?.boolValue == true && paid.json["payment"]?["project_id"]?.stringValue == "default")
        #expect(Entries.load().payments.first?.amount == 1250.5)
        let list = TestData.call("list_payments", ["from": "2026-12-01", "to": "2026-12-31"]).json
        #expect(list["count"]?.intValue == 1 && list["total"]?.numberValue == 1250.5)
        #expect(list["payments"]?.arrayValue?.first?["date"]?.stringValue == "2026-12-02")
        #expect(TestData.call("list_payments", ["client": "Other"]).json["count"]?.intValue == 0)
        #expect(TestData.call("undo").json["reverted_tool"]?.stringValue == "record_payment")
        #expect(Entries.load().payments.isEmpty)
    }

    @Test func agentSettingsAndProjects() {
        TestData.reset()
        let settings = TestData.call("get_settings").json
        #expect(settings["agent_access"]?["agent_can_change"]?.stringValue == "no")
        #expect(settings["default_rate"]?["agent_can_change"]?.stringValue == "yes")

        let changed = TestData.call("update_settings", ["default_rate": 95, "rounding_minutes": 6, "currency": "usd",
                                                         "ask_after_minutes": 45, "add_excluded_apps": ["com.example.vault"]])
        #expect(changed.json["saved"]?.boolValue == true, "\(changed.reply.text)")
        var s = WorklogSettings.load()
        #expect(s.defaultRate == 95 && s.roundingMinutes == 6 && s.currency == "USD" && s.askAfterMinutes == 45)
        #expect(s.excludedApps.contains("com.example.vault"))

        // The agent can't widen its own access, send data off the Mac, or make Worklog record more.
        for args: JSONValue in [["agent_read_only": false], ["agent_screenshot_access": true], ["agent_access": true],
                                ["draft_notes_with_claude": true], ["screenshots_enabled": true], ["capture_browser_tabs": true],
                                ["screenshot_retention_days": 1], ["excluded_apps": []], ["rounding_minutes": 10],
                                ["paused": true], ["made_up": 1], ["default_project_id": "nope"]] {
            #expect(TestData.call("update_settings", args).reply.isError, "\(args.text())")
        }
        // A refused call changes nothing, even the settings given alongside the refused one.
        #expect(TestData.call("update_settings", ["user_name": "X", "agent_access": true]).reply.isError)
        #expect(WorklogSettings.load() == s)
        #expect(TestData.call("update_settings", ["capture_window_titles": false]).json["saved"]?.boolValue == true)
        s = WorklogSettings.load()
        #expect(!s.captureWindowTitles && s.mcpEnabled && !s.mcpReadOnly)

        let created = TestData.call("create_project", ["name": "Shop", "client": "Acme", "rate": 120, "keywords": ["shop", " "]])
        #expect(created.json["saved"]?.boolValue == true)
        let newID = created.json["project"]?["project_id"]?.stringValue ?? ""
        #expect(WorklogSettings.load().project(newID)?.keywords == ["shop"])
        #expect(TestData.call("create_project", ["name": "shop", "client": "Acme"]).reply.isError)   // already there
        #expect(TestData.call("create_project", ["name": "Bad", "color": "blue"]).reply.isError)

        let updated = TestData.call("update_project", ["project_id": .string(newID), "rate": -1, "archived": true])
        #expect(updated.json["saved"]?.boolValue == true)
        let p = WorklogSettings.load().project(newID)
        #expect(p?.rate == nil && p?.archived == true)
        _ = TestData.call("update_project", ["project_id": "p2", "archived": true])
        #expect(TestData.call("update_project", ["project_id": "default", "archived": true]).reply.isError)   // the last one
        #expect(TestData.call("update_project", ["project_id": "missing", "name": "X"]).reply.isError)

        // MCP hints: reads are read-only; only purely additive writes are non-destructive.
        let tools = Dictionary(uniqueKeysWithValues: AgentAPI.tools.map { ($0.name, $0) })
        #expect(tools["record_payment"]?.additive == true && tools["set_invoiced"]?.additive == false)
        #expect(tools["set_invoiced"]?.idempotent == true && tools["undo"]?.idempotent == false)
        #expect(Set(AgentAPI.tools.map(\.name)).count == AgentAPI.tools.count)
    }
}
