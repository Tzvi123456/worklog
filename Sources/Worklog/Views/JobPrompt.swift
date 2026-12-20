import AppKit
import SwiftUI
import WorklogCore

enum JobPromptKind: Equatable {
    /// Back after a break: which project is this?
    case whichJob
    /// What is on screen looks like another project.
    case switchTo(String)
}

/// The small floating window that asks which project the user is working on. It stays above other
/// apps without taking the keyboard away from them.
@MainActor
final class JobPromptController {
    static let shared = JobPromptController()

    /// How long after the user is back the question appears. Long enough that it is seen to arrive,
    /// rather than found already sitting among the other windows as if it had been asked earlier.
    static let arrivalDelay: TimeInterval = 1.5

    private var panel: NSPanel?
    private var kind: JobPromptKind?
    private var arrival: Task<Void, Never>?

    /// True while this question is on screen.
    func isOnScreen(_ kind: JobPromptKind) -> Bool { self.kind == kind && panel?.isVisible == true }

    /// Shows the question, now or after `delay` seconds. It fades in either way.
    func show(_ kind: JobPromptKind, model: AppModel, after delay: TimeInterval = 0) {
        // A "Which project?" that is waiting or on its way is never replaced by a suggestion to switch.
        if self.kind == .whichJob, kind != .whichJob, panel?.isVisible == true || arrival != nil { return }
        closePanel()
        self.kind = kind
        guard delay > 0 else {
            present(kind, model: model)
            return
        }
        arrival = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.arrival = nil
            self.present(kind, model: model)
        }
    }

    /// Closes the window if it is showing this kind of question, or stops it from appearing.
    func close(_ kind: JobPromptKind) {
        if self.kind == kind { closePanel() }
    }

    private func present(_ kind: JobPromptKind, model: AppModel) {
        let view = JobPromptView(kind: kind, done: { [weak self] in self?.closePanel() }).environment(model)
        let host = NSHostingController(rootView: view)
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 240),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Worklog"
        window.contentViewController = host
        window.setContentSize(host.view.fittingSize)
        window.isFloatingPanel = true
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.center()
        window.alphaValue = 0
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            window.animator().alphaValue = 1
        }
        panel = window
        self.kind = kind
    }

    private func closePanel() {
        arrival?.cancel()
        arrival = nil
        panel?.close()
        panel = nil
        kind = nil
    }
}

struct JobPromptView: View {
    @Environment(AppModel.self) private var model
    let kind: JobPromptKind
    let done: () -> Void
    @State private var suggested: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch kind {
            case .whichJob: whichProject
            case .switchTo(let id): switchTo(id)
            }
        }
        .padding(18)
        .frame(width: 380)
        .task {
            // The guess gets better as more minutes are recorded.
            while !Task.isCancelled {
                suggested = await model.currentSuggestion()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    @ViewBuilder private var whichProject: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Which project are you working on?").font(.title3.weight(.semibold))
            Text("New time is held with no project until you choose.")
                .font(.callout).foregroundStyle(.secondary)
        }
        VStack(spacing: 6) {
            ForEach(model.activeProjects) { p in
                ProjectChoiceButton(project: p, note: note(for: p), action: { model.chooseJob(p.id); done() })
            }
            ProjectChoiceButton(project: Project.off, note: note(for: Project.off),
                                action: { model.chooseJob(Project.offID); done() })
                .help("This time isn't for any project. It is counted nowhere, and only the app you are in is recorded.")
        }
        HStack {
            Spacer()
            Button("Decide Later") { done() }
                .help("Keeps recording with no project. You can give the time a project later in the Timeline.")
        }
    }

    private func note(for project: Project) -> String? {
        if project.id == suggested { return "Looks like this one" }
        if suggested == nil, project.id == model.settings.lastJobID { return "Last used" }
        return nil
    }

    @ViewBuilder private func switchTo(_ id: String) -> some View {
        if let target = model.project(id) {
            VStack(alignment: .leading, spacing: 4) {
                Text("This looks like \(target.name)").font(.title3.weight(.semibold))
                Text("You are recording under \(model.currentProject?.name ?? "another project"). Nothing changes unless you switch.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ProjectChoiceButton(project: target, note: "Switch", action: { model.setCurrentProject(target.id); done() })
            HStack {
                Spacer()
                Button("Stay on \(model.currentProject?.name ?? "This Project")") { done() }
            }
        } else {
            Button("Close") { done() }
        }
    }
}

/// A project as a large row to click: its mark, name and client, like a row of Settings → Projects.
private struct ProjectChoiceButton: View {
    let project: Project
    let note: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ProjectBadge(project: project, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(project.name).fontWeight(.medium).lineLimit(1)
                    if !project.client.isEmpty, project.client != project.name {
                        Text(project.client).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let note { Badge(text: note) }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(Color.primary.opacity(hovering ? 0.09 : 0.045), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
