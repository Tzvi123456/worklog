import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WorklogCore

/// The notes for a day or a week on one screen: what each timesheet entry was, and what to tell
/// the client about it.
struct NotesView: View {
    @Environment(AppModel.self) private var model

    enum Span: String, CaseIterable, Identifiable {
        case day = "Day", week = "Week"
        var id: String { rawValue }
    }

    @State private var span: Span = .week
    @State private var anchor = Date()
    @State private var onlyIssues = false
    @State private var entries: [TimesheetEntry] = []
    @State private var loaded = false

    private var interval: (from: Date, to: Date) {
        let cal = Fmt.calendar
        let from = span == .day ? cal.startOfDay(for: anchor) : Fmt.weekStart(for: anchor)
        return (from, cal.date(byAdding: .day, value: span == .day ? 1 : 7, to: from) ?? from)
    }

    private var shown: [TimesheetEntry] { onlyIssues ? entries.filter { !$0.checks.isEmpty } : entries }
    /// Entries with something to fix before they are ready to copy.
    private var toFix: Int { entries.filter { !$0.checks.isEmpty }.count }
    private var total: TimeInterval { entries.reduce(0) { $0 + $1.seconds } }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    summary
                    if shown.isEmpty {
                        Text(!loaded ? "" : (entries.isEmpty ? "No tracked time in this period." : "Nothing to fix. Every entry is ready to copy."))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 120)
                    } else {
                        ForEach(days, id: \.self) { day in
                            daySection(day)
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
            }
        }
        .task(id: "\(model.version)-\(interval.from.timeIntervalSince1970)-\(span.rawValue)") {
            let range = interval
            let result = await model.timesheetEntries(from: range.from, to: range.to)
            guard !Task.isCancelled else { return }
            entries = result
            loaded = true
        }
    }

    private var days: [String] {
        var out: [String] = []
        for e in shown where !out.contains(e.day) { out.append(e.day) }
        // Newest day first: the recent days are the ones that still need notes.
        // Days are "YYYY-MM-DD", so sorting the text sorts by date.
        return out.sorted(by: >)
    }

    private func dayTitle(_ day: String) -> String {
        guard let date = SessionLoader.date(day: day, calendar: Fmt.calendar) else { return day }
        return date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    /// Stays at the top while the entries scroll: which period, what to show, and the export.
    private var toolbar: some View {
        HStack(spacing: 10) {
            Picker("Span", selection: $span) {
                ForEach(Span.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            HStack(spacing: 2) {
                Button { step(-1) } label: { Image(systemName: "chevron.left") }
                    .help("Previous \(span.rawValue.lowercased())")
                Button { step(1) } label: { Image(systemName: "chevron.right") }
                    .help("Next \(span.rawValue.lowercased())")
            }
            Button("Today") { anchor = Date() }
            Text(Fmt.dayRange(interval.from, Fmt.calendar.date(byAdding: .day, value: -1, to: interval.to) ?? interval.from))
                .font(.headline)
            Spacer()
            Picker("Show", selection: $onlyIssues) {
                Text("All").tag(false)
                Text(toFix == 0 ? "To fix" : "To fix (\(toFix))").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .help("Show every entry, or only the ones that aren't ready to copy yet")
            Button { export() } label: { Label("Export Timesheet…", systemImage: "square.and.arrow.up") }
                .disabled(entries.isEmpty)
                .help("CSV with one row per entry and its note for the client")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    /// The period at a glance: how much time, how many entries, and how far the notes are.
    private var summary: some View {
        HStack(spacing: 0) {
            figure("Time", Fmt.hm(total), detail: String(format: "%.2f hours", total / 3600))
            Divider().frame(height: 36)
            figure("Entries", "\(entries.count)", detail: "one per project per day")
            Divider().frame(height: 36)
            figure("Notes", "\(entries.count - toFix) of \(entries.count) ready",
                   detail: entries.isEmpty ? "nothing recorded" : (toFix == 0 ? "ready to copy" : "\(toFix) to fix"),
                   tint: entries.isEmpty ? .secondary : (toFix == 0 ? .green : .orange))
        }
        .padding(.vertical, 14)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
    }

    private func figure(_ title: String, _ value: String, detail: String, tint: Color = .secondary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            Text(detail).font(.caption).foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
    }

    private func daySection(_ day: String) -> some View {
        let list = shown.filter { $0.day == day }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(dayTitle(day)).font(.title3.weight(.semibold))
                Spacer()
                Text(Fmt.hm(list.reduce(0) { $0 + $1.seconds })).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            ForEach(list) { entry in
                NoteRow(entry: entry)
            }
        }
    }

    private func step(_ direction: Int) {
        anchor = Fmt.calendar.date(byAdding: .day, value: direction * (span == .day ? 1 : 7), to: anchor) ?? anchor
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        let last = Fmt.calendar.date(byAdding: .day, value: -1, to: interval.to) ?? interval.from
        panel.nameFieldStringValue = "Timesheet \(Timesheet.day(interval.from, calendar: Fmt.calendar)) to \(Timesheet.day(last, calendar: Fmt.calendar)).csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(SimpleCSV.timesheet(entries, settings: model.settings, calendar: Fmt.calendar).utf8).write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

/// One timesheet entry. On the left, what it was: project, time, status. On the right, what to
/// say about it: the note for the client, anything to fix, a draft to accept, and a private note.
private struct NoteRow: View {
    @Environment(AppModel.self) private var model
    let entry: TimesheetEntry

    private enum Field { case customer, internalNote }

    @State private var customer = ""
    @State private var internalNote = ""
    @State private var draft: String?
    @State private var draftSource = ""
    @State private var busy = false
    @State private var error: String?
    @State private var outgoing: String?
    @State private var showDetails = false
    @FocusState private var focus: Field?

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 18) {
                facts
                    .frame(width: 150, alignment: .leading)
                VStack(alignment: .leading, spacing: 8) {
                    noteHeader
                    noteField
                    if !liveChecks.isEmpty { fixes }
                    if let draft { draftBox(draft) }
                    if let error { Text(error).font(.caption).foregroundStyle(.orange) }
                    privateNote
                    if showDetails { details }
                }
            }
            .padding(14)
        }
        .onAppear { customer = entry.customerNote; internalNote = entry.internalNote }
        // A change from outside (an agent, another row merging) shows up unless this row is being typed in.
        .onChange(of: entry.customerNote) { _, new in if focus != .customer { customer = new } }
        .onChange(of: entry.internalNote) { _, new in if focus != .internalNote { internalNote = new } }
        .onChange(of: focus) { _, _ in save() }
        // Saves shortly after typing stops, so nothing is lost and the change log isn't one line per keystroke.
        .task(id: customer + "\u{1}" + internalNote) {
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { save() }
        }
        .onDisappear { save() }
        .sheet(item: Binding(get: { outgoing.map(Outgoing.init) }, set: { outgoing = $0?.text })) { item in
            SendPreview(text: item.text, model: model.settings.llmModel) { send in
                outgoing = nil
                switch send {
                case true?: Task { await askClaude(item.text) }
                case false?: Task { await draftOnThisMac() }
                case nil: break
                }
            }
        }
    }

    /// What the entry was.
    private var facts: some View {
        VStack(alignment: .leading, spacing: 5) {
            ProjectTag(project: model.project(entry.projectID))
            Text(Fmt.hm(entry.seconds)).font(.title2.weight(.semibold)).monospacedDigit()
            Text(String(format: "%.2f h", entry.seconds / 3600)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            Text(Fmt.range(entry.start, entry.end)).font(.caption).foregroundStyle(.secondary)
            if !entry.billable { Badge(text: "Not billable") }
            if entry.invoiced != .no { Badge(text: entry.invoiced == .yes ? "Invoiced" : "Partly invoiced") }
            Button { showDetails.toggle() } label: {
                Label(showDetails ? "Hide sessions" : "\(entry.sessions.count) session\(entry.sessions.count == 1 ? "" : "s")",
                      systemImage: showDetails ? "chevron.up" : "chevron.down")
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .help("What this entry is made of")
        }
    }

    private var noteHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: liveChecks.isEmpty ? "checkmark.circle.fill" : (liveChecks.contains(.missingNote) ? "circle" : "exclamationmark.circle.fill"))
                .foregroundStyle(liveChecks.isEmpty ? Color.green : Color.orange)
            Text("Note for the client").font(.callout.weight(.medium))
            Spacer(minLength: 0)
            if busy { ProgressView().controlSize(.small) }
            Button { suggest() } label: { Label("Suggest", systemImage: "sparkles") }
                .controlSize(.small)
                .disabled(busy)
                .help(model.settings.llmNotesEnabled ? "Draft a note. You will see exactly what is sent before anything leaves this Mac."
                                                     : "Draft a note on this Mac from window titles and commit messages")
        }
    }

    private var noteField: some View {
        TextField("What you did, in a sentence or two", text: $customer, axis: .vertical)
            .lineLimit(2...6)
            .textFieldStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(focus == .customer ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.12)))
            .focused($focus, equals: .customer)
            .onSubmit { save() }
    }

    /// What still has to be fixed, in words.
    private var fixes: some View {
        HStack(spacing: 6) {
            ForEach(liveChecks, id: \.self) { check in
                Text(fixLabel(check))
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.orange.opacity(0.18), in: Capsule())
                    .foregroundStyle(.orange)
            }
        }
    }

    private func fixLabel(_ check: EntryCheck) -> String {
        switch check {
        case .missingNote: "No note yet"
        case .under15Minutes: "Under 15 min"
        case .toolNameInNote: "Mentions " + liveToolNames.joined(separator: ", ")
        }
    }

    private var privateNote: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "lock").font(.caption).foregroundStyle(.tertiary)
            TextField("Private note, never shown to the client", text: $internalNote, axis: .vertical)
                .lineLimit(1...3)
                .textFieldStyle(.plain)
                .font(.callout)
                .foregroundStyle(.secondary)
                .focused($focus, equals: .internalNote)
                .onSubmit { save() }
        }
    }

    /// Checks follow what is typed, before it is saved.
    private var liveToolNames: [String] {
        var apps = Set<String>()
        for s in entry.sessions { for sample in s.samples { if let n = sample.appName { apps.insert(n) } } }
        return ToolNames.find(in: customer, extra: apps, ignoring: ToolNames.exceptions(model.settings))
    }

    private var liveChecks: [EntryCheck] {
        var out: [EntryCheck] = []
        if customer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(.missingNote) }
        if entry.seconds < 15 * 60 { out.append(.under15Minutes) }
        if !liveToolNames.isEmpty { out.append(.toolNameInNote) }
        return out
    }

    private func draftBox(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Draft (\(draftSource)) — not saved").font(.caption).foregroundStyle(.secondary)
            Text(text).textSelection(.enabled)
            HStack {
                Button("Use") { customer = text; draft = nil; save() }.keyboardShortcut(.defaultAction)
                Button("Edit") { customer = text; draft = nil; focus = .customer }
                Button("Discard") { draft = nil }
            }
            .controlSize(.small)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            Divider()
            ForEach(entry.sessions) { s in
                HStack {
                    Text(Fmt.range(s.start, s.end)).monospacedDigit().frame(width: 150, alignment: .leading)
                    Text(s.title).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(Fmt.hm(s.duration)).monospacedDigit()
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func save() {
        if customer.trimmingCharacters(in: .whitespacesAndNewlines) != entry.customerNote { model.setCustomerNote(entry.id, customer) }
        if internalNote.trimmingCharacters(in: .whitespacesAndNewlines) != entry.internalNote { model.setInternalNote(entry.id, internalNote) }
    }

    private var state: WorklogState { WorklogState(settings: model.settings, entries: model.entries, timesheet: model.timesheet) }

    private func suggest() {
        error = nil
        if model.settings.llmNotesEnabled {
            let ev = NoteSuggester.evidence(for: entry, state: state)
            outgoing = NoteSuggester.prompt(ev, entry: entry, project: model.project(entry.projectID))
        } else {
            Task { await draftOnThisMac() }
        }
    }

    /// Apple's on-device model when it is turned on and available, otherwise the rough local draft.
    /// Either way nothing leaves this Mac.
    private func draftOnThisMac() async {
        let ev = NoteSuggester.evidence(for: entry, state: state)
        if model.settings.onDeviceNotes, OnDeviceDrafter.status == .ready, let prompt = NoteSuggester.onDevicePrompt(ev) {
            busy = true
            defer { busy = false }
            do {
                let reply = try await OnDeviceDrafter.draft(prompt)
                let text = NoteSuggester.cleanDraft(reply, appNames: ev.appNames, settings: model.settings)
                if NoteSuggester.isUsable(text, prompt: prompt) {
                    draft = text
                    draftSource = "by Apple Intelligence on this Mac"
                    return
                }
            } catch {
                // Fall through to the rough draft, and say why it isn't the better one.
                self.error = "\(error.localizedDescription) Showing a rough draft instead."
            }
        }
        let text = NoteSuggester.localDraft(ev, settings: model.settings)
        if text.isEmpty { error = "Not enough recorded detail to draft a note for this entry." } else { draft = text; draftSource = "made on this Mac" }
    }

    private func askClaude(_ prompt: String) async {
        busy = true
        defer { busy = false }
        do {
            let text = try await NoteDrafter.draft(prompt: prompt, model: model.settings.llmModel, apiKey: APIKeyStore.load())
            var apps = Set<String>()
            for s in entry.sessions { for sample in s.samples { if let n = sample.appName { apps.insert(n) } } }
            draft = ToolNames.scrub(text, extra: apps, ignoring: ToolNames.exceptions(model.settings))
            draftSource = "by Claude"
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct Outgoing: Identifiable {
    let text: String
    var id: String { text }
}

/// Shows exactly what would leave this Mac, and lets the user stop it.
private struct SendPreview: View {
    let text: String
    let model: String
    /// true = send, false = draft locally instead, nil = cancel.
    let done: (Bool?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Send this to Anthropic?").font(.headline)
            Text("The text below goes to api.anthropic.com (model \(model)) using your API key. Nothing else is sent: no screenshots, no other entries.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            .frame(height: 280)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button("Draft on This Mac Instead") { done(false) }
                Spacer()
                Button("Cancel", role: .cancel) { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Send") { done(true) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}
