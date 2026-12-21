import SwiftUI
import WorklogCore

/// Status dot + label shared by the header and the menu bar panel.
struct TrackingStatusLabel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(text).fontWeight(.medium).foregroundStyle(model.isPaused || model.awaitingJob ? .orange : .primary)
        }
    }

    private var color: Color {
        if model.isPaused || model.awaitingJob { return .orange }
        return model.notWorking ? .secondary : .green
    }

    private var text: String {
        if model.settings.pausedIndefinitely { return "Paused" }
        if let until = model.settings.pausedUntil, until > Date() { return "Paused until \(Fmt.time(until))" }
        if model.awaitingJob { return "Waiting for a project" }
        if model.notWorking { return "Not working" }
        return "Tracking"
    }
}

/// The project new activity goes to, as a pop-up button showing its mark and name (the same kind of
/// control as Pause, so the header reads as one row). "Not Working" is always one of the choices.
struct CurrentProjectSwitcher: View {
    @Environment(AppModel.self) private var model
    var large = false

    var body: some View {
        Menu {
            Picker("Current project", selection: Binding(get: { model.settings.currentProjectID },
                                                          set: { model.setCurrentProject($0) })) {
                ForEach(model.activeProjects) { p in
                    ProjectMenuLabel(project: p).tag(p.id)
                }
                Divider()
                ProjectMenuLabel(project: Project.off).tag(Project.offID)
            }
            .pickerStyle(.inline)
        } label: {
            Label {
                Text(model.currentProject?.name ?? "Choose a Project")
            } icon: {
                Image(nsImage: ProjectMark.image(for: model.currentProject, side: 16))
            }
            .labelStyle(IconTitleLabelStyle())
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .controlSize(large ? .large : .regular)
        .fixedSize()
        .help("New activity goes to this project. Choose Not Working for time that isn't for any project.")
    }
}

/// Pause/Resume. Clicking pauses until you resume; the arrow offers timed pauses.
struct PauseControl: View {
    @Environment(AppModel.self) private var model
    var large = true
    @State private var showCustom = false
    @State private var customUntil = Date()

    var body: some View {
        Group {
            if model.isPaused {
                let resume = Button { model.resume() } label: {
                    Label("Resume", systemImage: "play.fill").labelStyle(IconTitleLabelStyle()).padding(.horizontal, 4)
                }
                if large {
                    resume.buttonStyle(.borderedProminent).tint(.orange)
                } else {
                    // The menu bar panel draws the system's prominent style see-through, so in dark
                    // mode the orange washed out to pale yellow behind white text. Paint it solid.
                    resume.buttonStyle(SolidButtonStyle(color: .orange))
                }
            } else {
                Menu {
                    Button("Pause for 30 minutes") { model.pause(minutes: 30) }
                    Button("Pause for 1 hour") { model.pause(minutes: 60) }
                    Button("Pause until…") {
                        customUntil = Date().addingTimeInterval(2 * 3600)
                        showCustom = true
                    }
                } label: {
                    Label("Pause", systemImage: "pause.fill").labelStyle(IconTitleLabelStyle())
                } primaryAction: {
                    model.pause(minutes: nil)
                }
                .menuStyle(.button)
                .buttonStyle(.bordered)
                .fixedSize()
                .help("Pause until you resume. Use the arrow for a timed pause.")
            }
        }
        .controlSize(large ? .large : .regular)
        .popover(isPresented: $showCustom, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                DatePicker("Pause until", selection: $customUntil, displayedComponents: .hourAndMinute)
                HStack {
                    Spacer()
                    Button("Cancel") { showCustom = false }
                    Button("Pause") {
                        // A time earlier than now means tomorrow.
                        let until = customUntil > Date() ? customUntil : customUntil.addingTimeInterval(86400)
                        model.pause(until: until)
                        showCustom = false
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
            .frame(width: 260)
        }
    }
}

struct TotalLabel: View {
    let title: String
    let seconds: TimeInterval

    var body: some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.secondary)
            Text(Fmt.hm(seconds)).fontWeight(.semibold).monospacedDigit()
        }
    }
}

/// Top bar of the Timeline: project, status, totals, Pause — and a banner when something needs fixing.
struct StatusHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                CurrentProjectSwitcher(large: true)
                TrackingStatusLabel()
                Spacer()
                TotalLabel(title: "Today", seconds: model.todayTotal)
                TotalLabel(title: "This week", seconds: model.weekTotal)
                PauseControl()
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)

            if let issue = model.issue {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(.orange).frame(width: 6, height: 6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(issue.message).font(.callout)
                        Text(issue.help).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    // Straight to the right list in System Settings, not to Worklog's own settings.
                    Button("Grant Access…") {
                        model.requestPermission(issue.kind)
                        Permissions.open(issue.pane)
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
            }
            if !model.pending.isEmpty { PendingJobsBar() }
            Divider()
        }
    }
}

/// Time recorded before a project was chosen: how much, what it looks like, and a way to file it.
struct PendingJobsBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            ProjectBadge(project: Project.unassigned, size: 16)
            Text("\(Fmt.hm(model.pendingTotal)) has no project yet.").font(.callout)
            if let suggested = model.pendingCommonSuggestion {
                Text("It looks like \(suggested.name).").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if let suggested = model.pendingCommonSuggestion {
                Button("Assign to \(suggested.name)") { model.assignPending(to: suggested.id) }
            } else if !model.pendingSuggestions.isEmpty {
                Button("Assign as Suggested") { model.assignPendingAsSuggested() }
                    .help("Gives each stretch the project its window titles point to. Stretches without a suggestion stay here.")
            }
            Menu("Assign All to…") {
                ForEach(model.activeProjects) { p in
                    Button { model.assignPending(to: p.id) } label: { ProjectMenuLabel(project: p) }
                }
                Divider()
                Button { model.assignPending(to: Project.offID) } label: { ProjectMenuLabel(project: Project.off) }
            }
            .fixedSize()
        }
        .controlSize(.small)
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
    }
}
