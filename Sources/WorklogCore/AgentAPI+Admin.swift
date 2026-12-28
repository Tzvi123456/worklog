import Foundation

// The bookkeeping and settings tools: marking work invoiced, recording payments, and changing
// settings and projects. They give an agent what the Reports and Settings screens give a person,
// with the same safeguards as every other write tool (dry_run, change_id, undo), plus one more:
// an agent can never widen its own access or what Worklog records. Those switches stay with the user.

extension AgentAPI {
    static func number(_ d: String) -> JSONValue { ["type": "number", "description": .string(d)] }

    static let adminTools: [Tool] = [
        Tool(name: "set_invoiced", description: "Marks timesheet entries as invoiced (invoiced: true) or not invoiced (false), like Reports → Invoicing in the app. Give entry_ids, or a date range with optional client/project_id. Only billable time is marked invoiced; non-billable entries are skipped. Marking entries as not invoiced needs override_invoiced: true, because invoiced entries are read-only. Preview with dry_run first when marking a range.",
             schema: schema(w(rangeProps.merging([
                "invoiced": bool("true = mark invoiced, false = mark not invoiced."),
                "entry_ids": strings("These entries. If given, from/to/client/project_id are ignored."),
                "client": str("Only this client name."), "project_id": str("Only this project."),
             ]) { a, _ in a }), required: ["invoiced"]), write: true),
        Tool(name: "list_payments", description: "Payments received from clients (recorded with record_payment or with Record Income in the app), with the total per currency. Without from/to, lists all of them.",
             schema: schema([
                "from": str("First local day, YYYY-MM-DD. Default: no limit."),
                "to": str("Last local day (inclusive). Default: same as from."),
                "client": str("Only payments for this client's projects."), "project_id": str("Only this project."),
             ]), write: false),
        Tool(name: "record_payment", description: "Records money received from a client (marks work as paid), like Reports → Invoicing → Record Income in the app. It only records the payment in Worklog: no money is moved anywhere.",
             schema: schema(w([
                "amount": number("Amount received, in the currency in settings. Must be more than 0."),
                "date": str("Day received, YYYY-MM-DD. Default: today."),
                "project_id": str("Project it pays for. Default: not tied to one project."),
                "client": str("Client name, when that client has exactly one project."),
                "note": str("Short note, e.g. the invoice number."),
             ]), required: ["amount"]), write: true),
        Tool(name: "get_settings", description: "Worklog's settings (projects are in list_projects). Each setting says whether an agent may change it with update_settings: 'yes', 'only_off' (an agent may turn it off but only the user can turn it on), 'only_add', 'only_raise', or 'no' (only the user, in Worklog's Settings).",
             schema: schema([:]), write: false),
        Tool(name: "update_settings", description: "Changes settings, by the names get_settings uses. Give only the ones to change. An agent cannot turn on agent access, writes or screenshot access, turn on sending notes to Claude, or make Worklog record more (turn on window titles, browser tabs or screenshots, remove an excluded app, keep screenshots for less time): those stay with the user. Pause and the current project have their own tools.",
             schema: schema([
                "user_name": str("Name used in exports."),
                "default_rate": number("Hourly rate for projects without their own rate."),
                "currency": str("Three-letter currency code, e.g. USD."),
                "rounding_minutes": int("Rounding in reports: 0, 6 or 15."),
                "default_project_id": str("Project new time goes to by default (not archived)."),
                "idle_threshold_minutes": int("Minutes without input before time counts as idle, 1-120."),
                "ask_which_project": bool("After a break, ask which project it is (with two or more projects)."),
                "ask_with_one_project": bool("Ask after a break even with only one project."),
                "ask_after_minutes": int("How long a break must be before asking, 5-480."),
                "suggest_switch": bool("Offer to switch when the screen points to another project."),
                "on_device_notes": bool("Draft note suggestions with Apple Intelligence on this Mac."),
                "tool_name_exceptions": strings("Words the tool-name check should not flag in customer notes (replaces the list)."),
                "claude_model": str("Model used by \"Draft notes with Claude\" when the user has turned it on."),
                "capture_window_titles": bool("Only false: stop recording window titles."),
                "capture_browser_tabs": bool("Only false: stop recording browser page addresses."),
                "screenshots_enabled": bool("Only false: stop taking screenshots."),
                "screenshot_interval_minutes": int("Minutes between screenshots, 1-120."),
                "screenshot_retention_days": int("Days screenshots are kept; may only be raised (up to 3650)."),
                "add_excluded_apps": strings("Bundle ids of apps never to record, e.g. com.apple.MobileSMS."),
                "dry_run": bool("If true, nothing is saved; the reply shows the before/after diff."),
             ]), write: true),
        Tool(name: "create_project", description: "Adds a project.",
             schema: schema(w([
                "name": str("Project name."), "client": str("Client name."),
                "rate": number("Hourly rate. Default: the default rate."),
                "paid": bool("false for a personal project (tracked, never billed). Default true."),
                "color": str("#RRGGBB. Default: the next colour in Worklog's palette."),
                "icon": str("An emoji or a letter shown for the project."),
                "keywords": strings("Words that point to this project in window titles, addresses or app names."),
                "repo_path": str("The project's repository folder (its commit messages feed note drafts)."),
             ]), required: ["name"]), write: true),
        Tool(name: "update_project", description: "Changes a project: name, client, rate, paid, colour, icon, keywords, repository folder, or archived. Archiving hides a project from pickers and keeps all its time; nothing is deleted. Changing the rate changes the amounts in reports for all of the project's time, past included.",
             schema: schema(w([
                "project_id": str("The project, from list_projects."),
                "name": str("New name."), "client": str("New client name."),
                "rate": number("New hourly rate. Pass a negative number to use the default rate."),
                "paid": bool("false = personal project (never billed)."),
                "color": str("#RRGGBB."), "icon": str("Emoji or letter; empty string removes it."),
                "keywords": strings("Replaces the keywords."), "repo_path": str("Repository folder; empty string removes it."),
                "archived": bool("Archive (true) or restore (false)."),
             ]), required: ["project_id"]), write: true),
    ]
}

extension AgentAPI.Context {
    typealias Failure = AgentAPI.Failure

    func number(_ key: String) -> Double? { args[key]?.numberValue }

    // MARK: Invoicing

    func setInvoiced() throws -> JSONValue {
        guard let mark = flag("invoiced") else { throw Failure("Missing required argument: invoiced (true or false).") }
        let ids = args["entry_ids"]?.arrayValue?.compactMap(\.stringValue)
        if ids == nil { _ = try range() }
        return try write("set_invoiced") { state in
            var list: [TimesheetEntry]
            if let ids {
                guard !ids.isEmpty else { throw Failure("entry_ids is empty.") }
                list = try ids.map { try entry($0, state) }
            } else {
                // "invoiced" here is what to set, not list_entries' filter of the same name.
                var lookup = self
                if case .object(var o) = args { o["invoiced"] = nil; lookup.args = .object(o) }
                list = try lookup.filteredEntries(state)
            }
            var skipped: [String] = []
            if mark {
                skipped = list.filter { !$0.billable }.map(\.id)
                list = list.filter(\.billable)
            } else if list.contains(where: { $0.invoiced != .no }), flag("override_invoiced") != true {
                throw Failure("Marking entries as not invoiced changes invoiced entries. Pass override_invoiced: true to do it.")
            }
            var sessions = 0, seconds = 0.0
            for e in list {
                for s in e.sessions where s.invoiced != mark {
                    state.entries.setInvoiced(s, mark); sessions += 1; seconds += s.duration
                }
            }
            var out: [String: JSONValue] = [
                "invoiced": .bool(mark), "entries": .array(list.map { .string($0.id) }),
                "sessions_changed": .number(Double(sessions)), "hours_changed": .number((seconds / 36).rounded() / 100),
            ]
            if !skipped.isEmpty {
                out["skipped_not_billable"] = .array(skipped.map { .string($0) })
            }
            return out
        }
    }

    // MARK: Payments

    func paymentJSON(_ p: Payment, _ s: WorklogSettings) -> JSONValue {
        let project = p.projectID.flatMap { s.project($0) }
        return .object([
            "payment_id": .string(p.id), "date": .string(Timesheet.day(p.date, calendar: calendar)),
            "amount": .number(p.amount), "currency": .string(s.currency),
            "project_id": p.projectID.map { .string($0) } ?? .null, "project": .string(project?.name ?? ""),
            "client": .string(project?.client ?? ""), "note": .string(p.note),
        ])
    }

    func listPayments() throws -> JSONValue {
        let state = WorklogState.load()
        var list = state.entries.payments.sorted { $0.date > $1.date }
        if string("from") != nil || string("to") != nil {
            let r = try range()
            list = list.filter { $0.date >= r.from && $0.date < r.to }
        }
        if let p = string("project_id") { list = list.filter { $0.projectID == p } }
        if let c = string("client") { list = list.filter { $0.projectID.flatMap { state.settings.project($0) }?.client == c } }
        let total = list.reduce(0) { $0 + $1.amount }
        return .object(["count": .number(Double(list.count)), "total": .number((total * 100).rounded() / 100),
                        "currency": .string(state.settings.currency),
                        "payments": .array(list.map { paymentJSON($0, state.settings) })])
    }

    func recordPayment() throws -> JSONValue {
        guard let amount = number("amount"), amount > 0, amount.isFinite else { throw Failure("amount must be a number more than 0.") }
        let dayText = string("date") ?? Timesheet.day(now, calendar: calendar)
        guard let day = SessionLoader.date(day: dayText, calendar: calendar) else { throw Failure("date must be YYYY-MM-DD.") }
        // Midday, so the payment stays on that day if the Mac's time zone moves a little.
        let date = calendar.date(byAdding: .hour, value: 12, to: day) ?? day
        let note = (string("note") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return try write("record_payment") { state in
            let project = try resolveProject(state)
            let payment = Payment(date: date, amount: (amount * 100).rounded() / 100, projectID: project, note: note)
            state.entries.payments.append(payment)
            return ["payment": paymentJSON(payment, state.settings)]
        }
    }

    // MARK: Settings

    /// What get_settings shows, and whether an agent may change each one.
    func getSettings() -> JSONValue {
        let s = WorklogSettings.load()
        func item(_ value: JSONValue, _ access: String) -> JSONValue { .object(["value": value, "agent_can_change": .string(access)]) }
        let strings: ([String]) -> JSONValue = { .array($0.map { .string($0) }) }
        return .object([
            "user_name": item(.string(s.userName), "yes"),
            "default_rate": item(.number(s.defaultRate), "yes"),
            "currency": item(.string(s.currency), "yes"),
            "rounding_minutes": item(.number(Double(s.roundingMinutes)), "yes"),
            "default_project_id": item(.string(s.defaultProjectID), "yes"),
            "idle_threshold_minutes": item(.number(Double(s.idleThresholdMinutes)), "yes"),
            "ask_which_project": item(.bool(s.askWhichJob), "yes"),
            "ask_with_one_project": item(.bool(s.askWithOneProject), "yes"),
            "ask_after_minutes": item(.number(Double(s.askAfterMinutes)), "yes"),
            "suggest_switch": item(.bool(s.suggestSwitch), "yes"),
            "on_device_notes": item(.bool(s.onDeviceNotes), "yes"),
            "tool_name_exceptions": item(strings(s.toolNameExceptions), "yes"),
            "claude_model": item(.string(s.llmModel), "yes"),
            "capture_window_titles": item(.bool(s.captureWindowTitles), "only_off"),
            "capture_browser_tabs": item(.bool(s.captureBrowserTabs), "only_off"),
            "screenshots_enabled": item(.bool(s.screenshotsEnabled), "only_off"),
            "screenshot_interval_minutes": item(.number(Double(s.screenshotIntervalMinutes)), "yes"),
            "screenshot_retention_days": item(.number(Double(s.screenshotRetentionDays)), "only_raise"),
            "excluded_apps": item(strings(s.excludedApps), "only_add"),
            "draft_notes_with_claude": item(.bool(s.llmNotesEnabled), "no"),
            "agent_access": item(.bool(s.mcpEnabled), "no"),
            "agent_read_only": item(.bool(s.mcpReadOnly), "no"),
            "agent_screenshot_access": item(.bool(s.mcpScreenshots), "no"),
            "paused": item(.bool(s.isPaused(at: now)), "use start_tracking, stop_tracking or pause_tracking"),
            "current_project_id": item(.string(s.currentProjectID), "use set_current_project"),
        ])
    }

    /// Names that exist but only the user may change.
    static let userOnlySettings: [String: String] = [
        "agent_access": "Allow AI agents to connect", "agent_read_only": "Read-only",
        "agent_screenshot_access": "Let agents see screenshots", "draft_notes_with_claude": "Draft notes with Claude",
        "excluded_apps": "the excluded apps list (an agent can only add with add_excluded_apps)",
    ]

    func updateSettings() throws -> JSONValue {
        guard case .object(let given) = args else { throw Failure("Arguments must be an object.") }
        let known = Set((AgentAPI.tools.first { $0.name == "update_settings" }?.schema["properties"]?.objectValue ?? [:]).keys)
        for key in given.keys.sorted() where !known.contains(key) {
            if let label = Self.userOnlySettings[key] {
                throw Failure("Only the user can change \(label), in Worklog → Settings. Nothing was changed.")
            }
            if ["paused", "paused_until", "current_project_id"].contains(key) {
                throw Failure("\(key) has its own tools: start_tracking, stop_tracking, pause_tracking, set_current_project. Nothing was changed.")
            }
            throw Failure("Unknown setting '\(key)'. get_settings lists them. Nothing was changed.")
        }
        guard given.keys.contains(where: { $0 != "dry_run" }) else { throw Failure("Give at least one setting to change.") }

        func intIn(_ key: String, _ range: ClosedRange<Int>) throws -> Int? {
            guard let v = given[key] else { return nil }
            guard let n = v.intValue, range.contains(n) else { throw Failure("\(key) must be a whole number from \(range.lowerBound) to \(range.upperBound).") }
            return n
        }
        func boolValue(_ key: String) throws -> Bool? {
            guard let v = given[key] else { return nil }
            guard let b = v.boolValue else { throw Failure("\(key) must be true or false.") }
            return b
        }
        func onlyOff(_ key: String) throws -> Bool? {
            guard let b = try boolValue(key) else { return nil }
            if b { throw Failure("Only the user can turn \(key) on, in Worklog → Settings: it makes Worklog record more. Nothing was changed.") }
            return false
        }
        func list(_ key: String) throws -> [String]? {
            guard let v = given[key] else { return nil }
            guard let a = v.arrayValue?.compactMap(\.stringValue) else { throw Failure("\(key) must be a list of text.") }
            return a.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }

        return try write("update_settings") { state in
            var s = state.settings
            if let v = given["user_name"] { guard let t = v.stringValue else { throw Failure("user_name must be text.") }; s.userName = t }
            if let v = given["default_rate"] {
                guard let n = v.numberValue, n >= 0, n.isFinite else { throw Failure("default_rate must be 0 or more.") }
                s.defaultRate = n
            }
            if let v = given["currency"] {
                guard let c = v.stringValue?.uppercased(), c.count == 3, c.allSatisfy(\.isLetter) else { throw Failure("currency must be a three-letter code such as USD.") }
                s.currency = c
            }
            if let n = try intIn("rounding_minutes", 0...15) {
                guard [0, 6, 15].contains(n) else { throw Failure("rounding_minutes must be 0, 6 or 15.") }
                s.roundingMinutes = n
            }
            if let v = given["default_project_id"] {
                guard let id = v.stringValue, s.project(id)?.archived == false else { throw Failure("default_project_id must be a project that is not archived. Use list_projects.") }
                s.defaultProjectID = id
            }
            if let n = try intIn("idle_threshold_minutes", 1...120) { s.idleThresholdMinutes = n }
            if let b = try boolValue("ask_which_project") { s.askWhichJob = b }
            if let b = try boolValue("ask_with_one_project") { s.askWithOneProject = b }
            if let n = try intIn("ask_after_minutes", 5...480) { s.askAfterMinutes = n }
            if let b = try boolValue("suggest_switch") { s.suggestSwitch = b }
            if let b = try boolValue("on_device_notes") { s.onDeviceNotes = b }
            if let l = try list("tool_name_exceptions") { s.toolNameExceptions = l }
            if let v = given["claude_model"] {
                guard let m = v.stringValue, !m.isEmpty, m.count < 100 else { throw Failure("claude_model must be a model name.") }
                s.llmModel = m
            }
            if let b = try onlyOff("capture_window_titles") { s.captureWindowTitles = b }
            if let b = try onlyOff("capture_browser_tabs") { s.captureBrowserTabs = b }
            if let b = try onlyOff("screenshots_enabled") { s.screenshotsEnabled = b }
            if let n = try intIn("screenshot_interval_minutes", 1...120) { s.screenshotIntervalMinutes = n }
            if let n = try intIn("screenshot_retention_days", 1...3650) {
                guard n >= s.screenshotRetentionDays else {
                    throw Failure("Only the user can shorten how long screenshots are kept (older ones would be removed). Nothing was changed.")
                }
                s.screenshotRetentionDays = n
            }
            if let add = try list("add_excluded_apps") {
                for id in add where !s.excludedApps.contains(id) { s.excludedApps.append(id) }
            }
            s.normalize()
            state.settings = s
            return [:]
        }
    }

    // MARK: Projects

    func validColor(_ key: String) throws -> String? {
        guard let c = string(key) else { return nil }
        let hex = c.hasPrefix("#") ? String(c.dropFirst()) : c
        guard hex.count == 6, hex.allSatisfy(\.isHexDigit) else { throw Failure("\(key) must look like #5E81AC.") }
        return "#" + hex.uppercased()
    }

    func cleanList(_ key: String) -> [String]? {
        args[key]?.arrayValue?.compactMap(\.stringValue)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    func projectJSON(_ p: Project, _ s: WorklogSettings) -> JSONValue {
        .object(["project_id": .string(p.id), "name": .string(p.name), "client": .string(p.client),
                 "rate": .number(s.rate(for: p.id)), "own_rate": p.rate.map { .number($0) } ?? .null,
                 "paid": .bool(p.paid), "archived": .bool(p.archived), "color": .string(p.color),
                 "icon": .string(p.icon ?? ""), "repo_path": .string(p.repoPath ?? ""),
                 "keywords": .array(p.keywords.map { .string($0) })])
    }

    func createProject() throws -> JSONValue {
        let name = try need("name").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Failure("name is empty.") }
        if let r = number("rate"), r < 0 || !r.isFinite { throw Failure("rate must be 0 or more.") }
        let color = try validColor("color")
        return try write("create_project") { state in
            let client = (string("client") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if state.settings.activeProjects.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame && $0.client == client }) {
                throw Failure("There is already a project '\(name)'\(client.isEmpty ? "" : " for \(client)"). Use update_project to change it.")
            }
            let palette = Project.palette
            let p = Project(name: name, client: client,
                            color: color ?? palette[state.settings.projects.count % palette.count],
                            rate: number("rate"), icon: string("icon").flatMap { $0.isEmpty ? nil : $0 },
                            repoPath: string("repo_path").flatMap { $0.isEmpty ? nil : $0 },
                            keywords: cleanList("keywords") ?? [], paid: flag("paid") ?? true)
            state.settings.projects.append(p)
            state.settings.normalize()
            return ["project": projectJSON(p, state.settings)]
        }
    }

    func updateProject() throws -> JSONValue {
        let id = try need("project_id")
        let color = try validColor("color")
        if let n = string("name"), n.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw Failure("name is empty.") }
        return try write("update_project") { state in
            guard let i = state.settings.projects.firstIndex(where: { $0.id == id }) else { throw Failure("No project '\(id)'. Use list_projects.") }
            var p = state.settings.projects[i]
            if let n = string("name") { p.name = n.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let c = string("client") { p.client = c.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let r = number("rate") {
                guard r.isFinite else { throw Failure("rate must be a number.") }
                p.rate = r < 0 ? nil : r
            }
            if let b = flag("paid") { p.paid = b }
            if let color { p.color = color }
            if let icon = string("icon") { p.icon = icon.isEmpty ? nil : icon }
            if let repo = string("repo_path") { p.repoPath = repo.isEmpty ? nil : repo }
            if let k = cleanList("keywords") { p.keywords = k }
            if let a = flag("archived") {
                if a, !p.archived, state.settings.activeProjects.count <= 1 {
                    throw Failure("This is the only project that is not archived. Create another one first.")
                }
                p.archived = a
            }
            state.settings.projects[i] = p
            state.settings.normalize()
            return ["project": projectJSON(p, state.settings),
                    "default_project_id": .string(state.settings.defaultProjectID),
                    "current_project_id": .string(state.settings.currentProjectID)]
        }
    }
}
