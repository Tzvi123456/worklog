import AppKit
import SwiftUI
import WorklogCore

struct DayGroup: Identifiable {
    let day: Date
    let sessions: [WorkSession]
    var id: Date { day }
    var total: TimeInterval { sessions.filter(\.counted).reduce(0) { $0 + $1.duration } }
}

enum SessionSheet: Identifiable {
    case add
    case editManual(ManualEntry)
    case split(WorkSession)
    case adjust(WorkSession)

    var id: String {
        switch self {
        case .add: "add"
        case .editManual(let m): "edit-" + m.id
        case .split(let s): "split-" + s.id
        case .adjust(let s): "adjust-" + s.id
        }
    }
}

struct TimelineView: View {
    @Environment(AppModel.self) private var model

    @State private var sessions: [WorkSession] = []
    @State private var loaded = false
    @State private var daysBack = 21
    @State private var projectFilter: String?
    @State private var expanded: Set<String> = []
    @State private var selection: Set<String> = []
    @State private var lastSelected: String?
    @State private var sheet: SessionSheet?
    @State private var showDeleted = false
    @State private var hasEarlier = false

    private var visible: [WorkSession] {
        sessions.filter { s in
            (showDeleted || !s.deleted) && (!model.multiProject || projectFilter == nil || s.projectID == projectFilter)
        }
    }

    private var deletedCount: Int { sessions.filter(\.deleted).count }

    private var groups: [DayGroup] {
        Dictionary(grouping: visible) { Fmt.calendar.startOfDay(for: $0.start) }
            .map { DayGroup(day: $0.key, sessions: $0.value.sorted { $0.start > $1.start }) }
            .sorted { $0.day > $1.day }
    }

    private var weekTotal: TimeInterval {
        let start = Fmt.weekStart(for: Date())
        return visible.filter { $0.counted && $0.start >= start }.reduce(0) { $0 + $1.duration }
    }

    var body: some View {
        VStack(spacing: 0) {
            StatusHeader()
            if !selection.isEmpty {
                selectionBar
            } else if model.multiProject {
                HStack {
                    ProjectFilterPicker(selection: $projectFilter)
                    Spacer()
                }
                .padding(.horizontal, 24).padding(.top, 12)
            }
            if loaded && visible.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        ForEach(groups) { group in
                            daySection(group)
                        }
                        if hasEarlier || deletedCount > 0 {
                            HStack(spacing: 16) {
                                if hasEarlier { Button("Show earlier") { daysBack += 28 } }
                                if deletedCount > 0 {
                                    Button(showDeleted ? "Hide deleted" : "Show \(deletedCount) deleted") { showDeleted.toggle() }
                                }
                            }
                            .buttonStyle(.link)
                            .frame(maxWidth: .infinity)
                            .padding(.bottom, 8)
                        }
                    }
                    .padding(.horizontal, 24).padding(.vertical, 16)
                    .frame(maxWidth: 900)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { sheet = .add } label: {
                    // The toolbar's glass capsule hugs the text; pad so both ends match.
                    Label("Add Time", systemImage: "plus")
                        .labelStyle(IconTitleLabelStyle())
                        .padding(.leading, 2)
                        .padding(.trailing, 6)
                }
                    .help("Add time for a call, meeting or work away from the Mac")
            }
        }
        .task(id: "\(model.version)-\(daysBack)") { await load() }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .add: ManualEntrySheet(existing: nil).environment(model)
            case .editManual(let entry): ManualEntrySheet(existing: entry).environment(model)
            case .split(let session): SplitSheet(session: session).environment(model)
            case .adjust(let session): AdjustSheet(session: session).environment(model)
            }
        }
    }

    private func load() async {
        let cal = Fmt.calendar
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date())) ?? Date()
        let from = cal.date(byAdding: .day, value: -daysBack, to: tomorrow) ?? tomorrow
        let result = await model.sessions(from: from, to: tomorrow)
        guard !Task.isCancelled else { return }
        sessions = result
        // "Show earlier" only appears when there is something earlier to show.
        let earliestLog = await model.store.earliestDay()
        let fromDay = Timestamp.day(from)
        hasEarlier = (earliestLog.map { $0 < fromDay } ?? false) || model.entries.manual.contains { $0.start < from }
        loaded = true
        selection.formIntersection(Set(result.map(\.id)))
    }

    /// Shown only while rows are selected (⌘-click or ⇧-click).
    private var selectionBar: some View {
        HStack(spacing: 12) {
            Text("\(selection.count) selected").fontWeight(.medium)
            if model.multiProject {
                Menu("Move to project…") {
                    ForEach(model.activeProjects) { p in
                        Button { model.setProject(selectedSessions, to: p.id); selection = [] } label: { ProjectMenuLabel(project: p) }
                    }
                }
                .fixedSize()
            }
            Button("Delete") { model.delete(selectedSessions); selection = [] }
            Spacer()
            Button("Clear") { selection = [] }.buttonStyle(.link)
        }
        .controlSize(.small)
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.08))
    }

    private var selectedSessions: [WorkSession] { sessions.filter { selection.contains($0.id) } }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "clock.badge.checkmark")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(.tertiary)
            Text(model.isPaused
                 ? "Recording is paused. Resume to start recording sessions."
                 : "Worklog is recording. Your first session will appear after a minute of activity.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func daySection(_ group: DayGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(Fmt.dayTitle(group.day)).font(.title3.weight(.semibold))
                Spacer()
                Text(Fmt.hm(group.total)).font(.title3).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            Card {
                ForEach(Array(group.sessions.enumerated()), id: \.element.id) { index, session in
                    if index > 0 { Divider().padding(.leading, 68) }
                    SessionRow(
                        session: session,
                        isExpanded: expanded.contains(session.id),
                        isSelected: selection.contains(session.id),
                        onTap: { tapped(session) },
                        sheet: $sheet)
                }
            }
        }
    }

    /// Click expands; ⌘-click or ⇧-click selects (for "Move to project…").
    private func tapped(_ session: WorkSession) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift), let last = lastSelected, selection.contains(last), let a = visibleOrder.firstIndex(of: last),
           let b = visibleOrder.firstIndex(of: session.id) {
            selection.formUnion(visibleOrder[min(a, b)...max(a, b)])
        } else if flags.contains(.command) || flags.contains(.shift) {
            if selection.contains(session.id) { selection.remove(session.id) } else { selection.insert(session.id) }
            lastSelected = session.id
        } else if !selection.isEmpty {
            selection = []
        } else {
            withAnimation(.easeInOut(duration: 0.22)) {
                if expanded.contains(session.id) { expanded.remove(session.id) } else { expanded.insert(session.id) }
            }
        }
    }

    private var visibleOrder: [String] { groups.flatMap { $0.sessions.map(\.id) } }
}

/// "All projects" + each active project.
struct ProjectFilterPicker: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: String?

    var body: some View {
        Picker("Project", selection: $selection) {
            Text("All projects").tag(String?.none)
            Divider()
            ForEach(model.activeProjects) { p in
                ProjectMenuLabel(project: p).tag(String?.some(p.id))
            }
        }
        .labelsHidden()
        .fixedSize()
    }
}

struct SessionRow: View {
    @Environment(AppModel.self) private var model
    let session: WorkSession
    let isExpanded: Bool
    let isSelected: Bool
    let onTap: () -> Void
    @Binding var sheet: SessionSheet?

    @State private var renaming = false
    @State private var draft = ""
    @State private var hovering = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 10)

                leadingIcon

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        title
                        if session.isManual { Badge(text: "Manual") }
                        if session.edited { Badge(text: "Edited") }
                        if session.invoiced { Badge(text: "Invoiced") }
                        if session.notWork { Badge(text: "Not work") }
                        if session.deleted { Badge(text: "Deleted") }
                        if session.unassigned, !session.notWork, !session.deleted { Badge(text: "Needs a project") }
                    }
                    HStack(spacing: 10) {
                        ProjectTag(project: model.project(session.projectID))
                        Text(Fmt.range(session.start, session.end)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.callout)
                }

                Spacer(minLength: 8)

                Button {
                    model.setBillable(session, !session.billable)
                } label: {
                    Image(systemName: "dollarsign")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(session.billable ? Color.accentColor : Color.secondary.opacity(0.35))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(session.billable ? "Billable" : "Not billable")

                Text(Fmt.hm(session.duration))
                    .font(.body.weight(.semibold)).monospacedDigit()
                    .frame(minWidth: 68, alignment: .trailing)

                menu
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
            .opacity(session.notWork || session.deleted ? 0.5 : 1)

            if isExpanded {
                SessionDetailView(session: session)
                    .padding(.leading, 68).padding(.trailing, 16).padding(.top, 4).padding(.bottom, 16)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(isSelected ? Color.accentColor.opacity(0.12) : .clear)
        .clipped()
        .onHover { hovering = $0 }
        .contextMenu { menuItems }
    }

    /// The app the session was mostly spent in (a person for manual entries).
    @ViewBuilder private var leadingIcon: some View {
        if let app = dominantApp {
            AppIconView(bundleID: app, name: session.samples.first { $0.app == app }?.displayApp, size: 26)
        } else {
            Image(systemName: session.isManual ? "person.fill" : "clock")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                .frame(width: 26, height: 26)
        }
    }

    private var dominantApp: String? {
        var counts: [String: Int] = [:]
        for s in session.samples { if let app = s.app { counts[app, default: 0] += 1 } }
        return counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    @ViewBuilder private var title: some View {
        if renaming {
            TextField("Description", text: $draft)
                .textFieldStyle(.plain)
                .focused($titleFocused)
                .onSubmit { commitRename() }
                .onExitCommand { renaming = false }
                .onChange(of: titleFocused) { _, focused in if !focused && renaming { commitRename() } }
                .frame(minWidth: 160, maxWidth: 360)
        } else {
            Text(session.title)
                .fontWeight(.medium)
                .lineLimit(1)
                .strikethrough(session.notWork)
                .onTapGesture { beginRename() }
                .layoutPriority(1)
        }
    }

    private func beginRename() {
        draft = session.title
        renaming = true
        titleFocused = true
    }

    private func commitRename() {
        renaming = false
        model.rename(session, to: draft)
    }

    private var menu: some View {
        Menu { menuItems } label: {
            Image(systemName: "ellipsis").frame(width: 22, height: 20).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    @ViewBuilder private var menuItems: some View {
        if session.deleted {
            Button("Restore") { model.restore(session) }
        } else {
            Button("Rename") { beginRename() }
            // With one project there is still somewhere to move time that has none, or was "not working".
            if model.multiProject || session.off || session.unassigned {
                Menu("Change project") {
                    ForEach(model.activeProjects) { p in
                        // A ticked item for the session's project; choosing another moves it there.
                        Toggle(isOn: Binding(get: { p.id == session.projectID },
                                             set: { _ in model.setProject([session], to: p.id) })) {
                            ProjectMenuLabel(project: p)
                        }
                    }
                }
            }
            if session.isManual {
                Button("Edit…") { if let entry = model.manualEntry(for: session) { sheet = .editManual(entry) } }
            } else {
                Button("Split at time…") { sheet = .split(session) }
                    .disabled(session.duration < 120)
                Button("Adjust start/end…") { sheet = .adjust(session) }
                Divider()
                Button(session.notWork ? "Mark as work" : "Mark not work") { model.setNotWork(session, !session.notWork) }
                Button("Reset to automatic") { model.resetToAutomatic(session) }
            }
            Divider()
            Button("Delete", role: .destructive) { model.delete([session]) }
        }
    }
}
