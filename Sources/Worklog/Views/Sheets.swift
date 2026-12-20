import SwiftUI
import WorklogCore

/// "+ Add time" — calls, meetings, off-computer work. Also edits an existing manual entry.
struct ManualEntrySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let existing: ManualEntry?

    @State private var date = Date()
    @State private var start = Date().addingTimeInterval(-3600)
    @State private var end = Date()
    @State private var title = ""
    @State private var projectID = ""
    @State private var billable = true

    private var interval: (start: Date, end: Date) {
        let cal = Fmt.calendar
        func combine(_ time: Date) -> Date {
            let t = cal.dateComponents([.hour, .minute], from: time)
            return cal.date(bySettingHour: t.hour ?? 0, minute: t.minute ?? 0, second: 0, of: date) ?? date
        }
        return (combine(start), combine(end))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Description", text: $title, prompt: Text("Client call"))
                DatePicker("Date", selection: $date, displayedComponents: .date)
                DatePicker("Start", selection: $start, displayedComponents: .hourAndMinute)
                DatePicker("End", selection: $end, displayedComponents: .hourAndMinute)
                if model.multiProject {
                    Picker("Project", selection: $projectID) {
                        ForEach(model.activeProjects) { p in ProjectMenuLabel(project: p).tag(p.id) }
                    }
                }
                Toggle("Billable", isOn: $billable)
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            HStack {
                if interval.end > interval.start {
                    Text(Fmt.hm(interval.end.timeIntervalSince(interval.start))).monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Text("End must be after start").foregroundStyle(.orange)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(existing == nil ? "Add" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(interval.end <= interval.start)
            }
            .padding(16)
        }
        .frame(width: 400)
        .onAppear {
            if let e = existing {
                date = e.start; start = e.start; end = e.end; title = e.title; projectID = e.projectID; billable = e.billable
            } else {
                // Time added by hand always goes to a real project: the default one while Worklog is
                // waiting to hear which project it is, or while the user is not working.
                let current = model.settings.currentProjectID
                projectID = current == Project.unassignedID || current == Project.offID ? model.settings.defaultProjectID : current
            }
        }
    }

    private func save() {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var entry = existing ?? ManualEntry(start: interval.start, end: interval.end, title: name, projectID: projectID)
        entry.start = interval.start
        entry.end = interval.end
        entry.title = name.isEmpty ? "Manual entry" : name
        entry.projectID = projectID
        entry.billable = billable
        model.saveManual(entry)
        dismiss()
    }
}

struct SplitSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: WorkSession
    @State private var time = Date()

    private var valid: Bool { time > session.start && time < session.end }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Split session").font(.headline)
            Text("\(session.title)\n\(Fmt.range(session.start, session.end))")
                .font(.callout).foregroundStyle(.secondary)
            DatePicker("Split at", selection: $time, in: session.start...session.end, displayedComponents: .hourAndMinute)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Split") { model.split(session, at: time); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!valid)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear {
            let mid = session.start.addingTimeInterval(session.duration / 2)
            time = Date(timeIntervalSince1970: (mid.timeIntervalSince1970 / 60).rounded() * 60)
        }
    }
}

struct AdjustSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: WorkSession
    @State private var start = Date()
    @State private var end = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Adjust start and end").font(.headline)
            Text(session.title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            DatePicker("Start", selection: $start, displayedComponents: [.date, .hourAndMinute])
            DatePicker("End", selection: $end, displayedComponents: [.date, .hourAndMinute])
            HStack {
                if end > start {
                    Text(Fmt.hm(end.timeIntervalSince(start))).monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Text("End must be after start").foregroundStyle(.orange)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { model.adjust(session, start: start, end: end); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(end <= start)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { start = session.start; end = session.end }
    }
}
