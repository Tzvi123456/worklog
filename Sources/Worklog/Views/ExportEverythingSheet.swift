import AppKit
import SwiftUI
import WorklogCore

/// Lets the export thread see a cancel request from the main thread.
private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

/// Options and progress for "Export Everything": a folder of linked CSV files with a README and data dictionary.
struct ExportEverythingSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State var from: Date
    @State var to: Date
    @State var projectID: String?
    @State private var copyScreenshots = false
    @State private var redact = false
    @State private var includeAll = true
    @State private var zip = false
    @State private var running = false
    @State private var fraction = 0.0
    @State private var message = ""
    @State private var result: URL?
    @State private var failure: String?
    @State private var cancel = CancelFlag()

    init(from: Date, to: Date, projectID: String?) {
        _from = State(initialValue: from)
        // The sheet shows an inclusive last day; `to` comes in exclusive.
        _to = State(initialValue: Fmt.calendar.date(byAdding: .day, value: -1, to: to) ?? to)
        _projectID = State(initialValue: projectID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export Everything").font(.headline)
            Text("Every piece of information Worklog records, as linked tables: clients, projects, timesheet entries, sessions, raw activity, screenshots, edits and settings, with a README and a data dictionary.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                DatePicker("From", selection: $from, displayedComponents: .date)
                DatePicker("To", selection: $to, displayedComponents: .date)
                if model.multiProject {
                    Picker("Project", selection: $projectID) {
                        Text("All projects").tag(String?.none)
                        ForEach(model.settings.projects) { p in
                            ProjectMenuLabel(project: p).tag(String?.some(p.id))
                        }
                    }
                }
                Toggle("Copy screenshot files into the export", isOn: $copyScreenshots)
                    .help("Off: the export lists each screenshot's path, size and checksum. On: the images are copied too, which can make it very large.")
                Toggle("Redact window titles and URLs", isOn: $redact)
                Toggle("Also write one combined file (all.csv)", isOn: $includeAll)
                Toggle("Compress into a .zip", isOn: $zip)
            }
            .disabled(running)
            if running || result != nil {
                ProgressView(value: fraction) { Text(message).font(.caption).foregroundStyle(.secondary) }
            }
            if let failure { Text(failure).font(.caption).foregroundStyle(.orange) }
            HStack {
                if let result {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result]) }
                }
                Spacer()
                if running {
                    Button("Cancel") { cancel.set() }
                } else {
                    Button(result == nil ? "Cancel" : "Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(result == nil ? "Export…" : "Export Again…") { start() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func start() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Choose where to put the export folder"
        guard panel.runModal() == .OK, let parent = panel.url else { return }

        let cal = Fmt.calendar
        let first = cal.startOfDay(for: min(from, to))
        var options = FullExport.Options(from: first, to: cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: max(from, to))) ?? first)
        options.projectIDs = projectID.map { [$0] }
        options.copyScreenshots = copyScreenshots
        options.redact = redact
        options.includeAll = includeAll
        options.zip = zip
        let state = WorklogState(settings: model.settings, entries: model.entries, timesheet: model.timesheet)
        let flag = CancelFlag()
        cancel = flag
        running = true; result = nil; failure = nil; fraction = 0; message = "Starting"

        // Off the main thread, streaming to disk day by day, so the window stays responsive.
        Task.detached(priority: .userInitiated) {
            do {
                let out = try FullExport.run(options: options, into: parent, state: state, calendar: cal, progress: { value, text in
                    Task { @MainActor in fraction = value; message = text }
                }, shouldContinue: { !flag.isSet })
                await MainActor.run {
                    running = false
                    if out.cancelled { failure = "Cancelled. The partial export was left in place." } else { result = out.url; fraction = 1; message = "Done" }
                }
            } catch {
                await MainActor.run { running = false; failure = error.localizedDescription }
            }
        }
    }
}
