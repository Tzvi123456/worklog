import AppKit
import SwiftUI
import WorklogCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var logBytes: Int64 = 0
    @State private var shotBytes: Int64 = 0
    @State private var confirmDeleteShots = false
    @State private var apiKey = ""
    /// Re-read on every redraw (cheap), so turning on Apple Intelligence shows up when you come back.
    private var onDevice: OnDeviceDrafter.Status { OnDeviceDrafter.status }
    @State private var copied = ""
    @State private var editing: ProjectSelection?
    @State private var tab: SettingsTab = .general
    /// Mirrors the updater's own setting, so the switch redraws when it changes.
    @State private var updateChecks = false

    var body: some View {
        VStack(spacing: 0) {
            SettingsTabBar(selection: $tab)
                .padding(.top, 14)
                .padding(.bottom, 4)
            Form {
                switch tab {
                case .general: general
                case .projects: projects
                case .billing: billing
                case .notes: notes
                case .privacy: privacy
                }
            }
            .formStyle(.grouped)
        }
        .sheet(item: $editing) { selection in
            ProjectEditor(projectID: selection.id)
        }
        .task { await measureStorage() }
        .task { apiKey = APIKeyStore.load() }
        .onAppear { model.refreshStatus() }
        // Coming back from System Settings: read the permissions again.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshStatus()
        }
        .confirmationDialog("Delete all screenshots?", isPresented: $confirmDeleteShots) {
            Button("Delete All Screenshots", role: .destructive) {
                try? FileManager.default.removeItem(at: Paths.screenshots)
                Paths.ensureDirectories()
                Task { await measureStorage() }
            }
        } message: {
            Text("Logs and sessions are kept. This can't be undone.")
        }
    }

    /// How Worklog records, and which details it keeps.
    @ViewBuilder private var general: some View {
        @Bindable var model = model
        Section {
            Toggle("Open Worklog at login", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
            ChoiceRow(title: "Idle threshold", value: $model.settings.idleThresholdMinutes, choices: [2, 3, 5, 10, 15, 20, 30], unit: "min")
            if let error = model.lastError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
        } header: {
            Text("Recording")
        } footer: {
            Text("Worklog records while it is open. Closing its window leaves it running in the menu bar; quitting it stops recording until you open it again.")
                .font(.caption).foregroundStyle(.secondary)
        }

        Section {
            LabeledContent("Version", value: WorklogInfo.version)
            if Updates.available {
                Toggle("Check for updates automatically", isOn: Binding(get: { updateChecks },
                                                                        set: { updateChecks = $0; Updates.checksAutomatically = $0 }))
                    .onAppear { updateChecks = Updates.checksAutomatically }
                LabeledContent("New versions") {
                    Button("Check for Updates…") { Updates.check() }
                }
            }
        } header: {
            Text("Updates")
        } footer: {
            Text(Updates.available
                 ? "Checking asks the download site whether there is a newer version; nothing about you or your work is sent. An update is installed only if it carries Worklog's signature."
                 : "This copy of Worklog was built without an update address, so it can't update itself.")
                .font(.caption).foregroundStyle(.secondary)
        }

        Section("Details captured") {
            Toggle("Window titles", isOn: $model.settings.captureWindowTitles)
            Toggle("Browser tabs in Safari and Chrome", isOn: $model.settings.captureBrowserTabs)
            Toggle("Screenshots", isOn: $model.settings.screenshotsEnabled)
            if model.settings.screenshotsEnabled {
                ChoiceRow(title: "Screenshot interval", value: $model.settings.screenshotIntervalMinutes, choices: [1, 2, 5, 10, 15, 30], unit: "min")
                ChoiceRow(title: "Keep screenshots for", value: $model.settings.screenshotRetentionDays, choices: [7, 14, 30, 60, 90, 180, 365], unit: "days")
                excludedApps
            }
        }
    }

    /// The projects, and how Worklog moves between them.
    @ViewBuilder private var projects: some View {
        @Bindable var model = model
        Section {
            ForEach(model.settings.projects) { project in
                ProjectListRow(project: project,
                               isDefault: project.id == model.settings.defaultProjectID,
                               rate: rateText(for: project)) { editing = ProjectSelection(id: project.id) }
            }
            Button {
                let color = Project.palette[model.settings.projects.count % Project.palette.count]
                let project = Project(name: "New Project", color: color)
                model.settings.projects.append(project)
                editing = ProjectSelection(id: project.id)
            } label: { Label("Add Project", systemImage: "plus") }
        } header: {
            Text("Projects")
        } footer: {
            Text("Click a project to change its icon, its rate, and the folder and keywords Worklog recognises it by.")
                .font(.caption).foregroundStyle(.secondary)
        }

        Section {
            Toggle("Ask which project when I start working", isOn: $model.settings.askWhichJob)
            if model.settings.askWhichJob {
                Toggle("Ask even when there is only one project", isOn: $model.settings.askWithOneProject)
                ChoiceRow(title: "Ask again after a break of", value: $model.settings.askAfterMinutes, choices: [10, 15, 30, 60, 120], unit: "min")
            }
            Toggle("Suggest switching when the work looks like another project", isOn: $model.settings.suggestSwitch)
        } header: {
            Text("Switching projects")
        } footer: {
            Text(model.settings.asksAfterEveryBreak
                 ? "After a break, new time is held as \"No project yet\" until you answer; it is in no total and no timesheet until it has a project. You can always answer Not Working. Worklog suggests a project from each one's keywords and repository folder, and never assigns or switches by itself."
                 : "With one project there is normally nothing to ask. If you also use this Mac for other things, turn on \"Ask even when there is only one project\": the answer is then that project or Not Working. After you choose Not Working yourself, Worklog always asks when you come back.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Who is billing, and at what rate.
    @ViewBuilder private var billing: some View {
        @Bindable var model = model
        Section("Billing") {
            TextField("My name", text: $model.settings.userName)
            TextField("Default hourly rate", value: $model.settings.defaultRate, format: .number)
            Picker("Currency", selection: $model.settings.currency) {
                ForEach(currencies, id: \.self) { Text($0).tag($0) }
            }
            Picker("Rounding for reports", selection: $model.settings.roundingMinutes) {
                Text("None").tag(0)
                Text("6 minutes").tag(6)
                Text("15 minutes").tag(15)
            }
        }
    }

    /// Notes for the client, and the AI help that can write them.
    @ViewBuilder private var notes: some View {
        @Bindable var model = model
        Section {
            Toggle("Draft notes with Apple Intelligence", isOn: $model.settings.onDeviceNotes)
                .disabled(onDevice != .ready)
        } header: {
            Text("Customer notes")
        } footer: {
            Group {
                if case .unavailable(let reason) = onDevice {
                    Text("Not available on this Mac: \(reason) Suggest makes a rough draft instead.")
                } else if model.settings.onDeviceNotes {
                    Text("Suggest writes a draft with Apple's model, which runs on this Mac: nothing is sent anywhere. Read it before you use it; it can get details wrong.")
                } else {
                    Text("Off: Suggest makes a rough draft from window titles and commit messages.")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }

        Section {
            Toggle("Draft notes with Claude", isOn: $model.settings.llmNotesEnabled)
            if model.settings.llmNotesEnabled {
                SecureField("Anthropic API key", text: $apiKey)
                    .onSubmit { APIKeyStore.save(apiKey) }
                    .onChange(of: apiKey) { _, new in APIKeyStore.save(new) }
                TextField("Model", text: $model.settings.llmModel)
            }
            TextField("Words the tool-name check should allow", text: Binding(
                get: { model.settings.toolNameExceptions.joined(separator: ", ") },
                set: { model.settings.toolNameExceptions = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }),
                prompt: Text("e.g. Notes, Teams"))
        } footer: {
            Text(model.settings.llmNotesEnabled
                 ? "When you press Suggest, Worklog shows the exact text first, then sends only that text (the entry's project, date, window and page titles, website names, commit messages and your earlier notes for the project) to api.anthropic.com. No screenshots. The key is kept in your Keychain."
                 : "Off: nothing is sent anywhere. Turn on to draft with Claude through the Anthropic API instead, using your own key. Claude's drafts are usually better, and Worklog shows you exactly what will be sent first.")
                .font(.caption).foregroundStyle(.secondary)
        }

        Section {
            Toggle("Allow AI agents to connect", isOn: $model.settings.mcpEnabled)
            if model.settings.mcpEnabled {
                Toggle("Read-only (agents can look but not change anything)", isOn: $model.settings.mcpReadOnly)
                Toggle("Let agents see screenshots", isOn: $model.settings.mcpScreenshots)
                LabeledContent("Claude Code") {
                    Button(copied == "code" ? "Copied" : "Copy Setup Command") { copy("claude mcp add --scope user worklog -- \"\(mcpPath)\"", "code") }
                }
                LabeledContent("Claude Desktop") {
                    Button(copied == "desktop" ? "Copied" : "Copy Config") {
                        copy("{\n  \"mcpServers\": {\n    \"worklog\": {\n      \"command\": \"\(mcpPath)\"\n    }\n  }\n}", "desktop")
                    }
                }
            }
        } header: {
            Text("AI agents (MCP)")
        } footer: {
            Text("A local MCP server inside Worklog lets an agent such as Claude Code read your entries and write notes. It runs only when the agent starts it, talks to it directly on this Mac and opens no network port. Every change an agent makes is logged and can be undone. Screenshots can show private or other clients' information, so they have their own switch.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// What Worklog is allowed to see, and what it has stored.
    @ViewBuilder private var privacy: some View {
        Section {
            PermissionRow(title: "Accessibility", detail: "Window titles", granted: model.permissions.accessibility,
                          kind: .accessibility, pane: .accessibility)
            PermissionRow(title: "Screen Recording", detail: "Screenshots", granted: model.permissions.screenRecording,
                          kind: .screenRecording, pane: .screenRecording)
            PermissionRow(title: "Automation", detail: "Browser tabs in Safari and Chrome",
                          granted: model.permissions.automation ?? false, kind: .automation, pane: .automation)
        } header: {
            Text("Permissions")
        } footer: {
            Text("All optional, and listed as Worklog in System Settings. Screen Recording takes effect after you quit and reopen Worklog. Automation can be granted while Safari or Chrome is open.")
                .font(.caption).foregroundStyle(.secondary)
        }

        Section("Data") {
            LabeledContent("Logs", value: Fmt.bytes(logBytes))
            LabeledContent("Screenshots", value: Fmt.bytes(shotBytes))
            HStack {
                Button("Show Data Folder in Finder") { NSWorkspace.shared.open(Paths.root) }
                Spacer()
                Button("Delete All Screenshots…", role: .destructive) { confirmDeleteShots = true }
                    .disabled(shotBytes == 0)
            }
        }
    }

    private var mcpPath: String { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/WorklogMCP").path }

    private func copy(_ text: String, _ what: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = what
    }

    private var currencies: [String] {
        var list = ["USD", "EUR", "GBP", "CAD", "AUD", "ILS", "CHF", "JPY"]
        if !list.contains(model.settings.currency) { list.insert(model.settings.currency, at: 0) }
        return list
    }

    private var excludedApps: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Skip these apps")
                Spacer()
                Button("Add App…") { addExcludedApp() }.controlSize(.small)
            }
            ForEach(model.settings.excludedApps, id: \.self) { id in
                HStack {
                    Text(appName(id)).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        model.settings.excludedApps.removeAll { $0 == id }
                    } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                .font(.callout)
            }
        }
    }

    private func appName(_ bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        let known = ["com.1password.1password": "1Password", "com.agilebits.onepassword7": "1Password 7",
                     "com.apple.keychainaccess": "Keychain Access", "com.apple.MobileSMS": "Messages",
                     "com.apple.systempreferences": "System Settings"]
        return known[bundleID] ?? bundleID
    }

    private func addExcludedApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, !model.settings.excludedApps.contains(id) {
                model.settings.excludedApps.append(id)
            }
        }
    }

    /// The rate the project bills at: its own, or the default.
    private func rateText(for project: Project) -> String {
        "\(model.settings.rate(for: project.id).formatted()) \(model.settings.currency) per hour"
    }

    private func measureStorage() async {
        let sizes = await Task.detached(priority: .utility) { (Self.size(of: Paths.logs), Self.size(of: Paths.screenshots)) }.value
        logBytes = sizes.0
        shotBytes = sizes.1
    }

    nonisolated private static func size(of directory: URL) -> Int64 {
        guard let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}

/// The pages of Settings.
private enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General", projects = "Projects", billing = "Billing", notes = "Notes", privacy = "Privacy"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .projects: "folder"
        case .billing: "dollarsign.circle"
        case .notes: "text.bubble"
        case .privacy: "hand.raised"
        }
    }
}

/// The row of pages at the top of Settings: an icon over a name, like the toolbar of a Mac
/// settings window.
private struct SettingsTabBar: View {
    @Binding var selection: SettingsTab

    var body: some View {
        HStack(spacing: 4) {
            ForEach(SettingsTab.allCases) { tab in
                Button { selection = tab } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.symbol).font(.system(size: 17)).frame(height: 20)
                        Text(tab.rawValue).font(.caption)
                    }
                    .frame(width: 84, height: 50)
                    .foregroundStyle(selection == tab ? Color.accentColor : Color.secondary)
                    .background(selection == tab ? Color.primary.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// A pop-up of sensible values, so these rows match Currency and Rounding.
private struct ChoiceRow: View {
    let title: String
    @Binding var value: Int
    let choices: [Int]
    let unit: String

    /// Keeps a value that isn't one of the presets (e.g. set in an earlier version) selectable.
    private var options: [Int] { (choices + [value]).sorted().reduce(into: []) { if $0.last != $1 { $0.append($1) } } }

    var body: some View {
        Picker(title, selection: $value) {
            ForEach(options, id: \.self) { option in
                Text("\(option) \(unit)").tag(option)
            }
        }
    }
}

/// Which project the editor sheet is open for.
private struct ProjectSelection: Identifiable {
    let id: String
}

/// One project in the Settings list: its mark, name, client, rate. Click to edit.
private struct ProjectListRow: View {
    let project: Project
    let isDefault: Bool
    let rate: String
    let edit: () -> Void

    var body: some View {
        Button(action: edit) {
            HStack(spacing: 10) {
                ProjectBadge(project: project, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(project.name.isEmpty ? "Untitled Project" : project.name).fontWeight(.medium).lineLimit(1)
                        if isDefault { Badge(text: "Default") }
                        if !project.paid { Badge(text: "Personal") }
                        if project.archived { Badge(text: "Archived") }
                    }
                    Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(project.paid ? rate : "Not billed").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(project.archived ? 0.55 : 1)
    }

    /// Client, then the repository folder's name if there is one.
    private var subtitle: String {
        var parts: [String] = []
        if !project.client.isEmpty, project.client != project.name { parts.append(project.client) }
        if let repo = project.repoPath, !repo.isEmpty { parts.append((repo as NSString).lastPathComponent) }
        return parts.isEmpty ? "No client" : parts.joined(separator: " · ")
    }
}

/// Everything about one project in one place: what it is called, how it looks, what it bills at,
/// how Worklog recognises it, and whether it is the default or archived.
private struct ProjectEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let projectID: String
    @State private var keywordText = ""

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            if let index = model.settings.projects.firstIndex(where: { $0.id == projectID }) {
                header(model.settings.projects[index])
                form($model.settings.projects[index])
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 480, height: 640)
        .onAppear { keywordText = model.settings.project(projectID)?.keywords.joined(separator: ", ") ?? "" }
    }

    /// The project as it will look everywhere else, updating as it is edited.
    private func header(_ project: Project) -> some View {
        HStack(spacing: 12) {
            ProjectBadge(project: project, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(project.name.isEmpty ? "Untitled Project" : project.name).font(.title3.weight(.semibold)).lineLimit(1)
                Text(project.client.isEmpty ? "No client" : project.client).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 4)
    }

    private func form(_ project: Binding<Project>) -> some View {
        let value = project.wrappedValue
        let isDefault = model.settings.defaultProjectID == value.id
        let defaultRate = "\(model.settings.defaultRate.formatted()) \(model.settings.currency) per hour"
        return Form {
            Section("Project") {
                TextField("Name", text: project.name)
                TextField("Client", text: project.client, prompt: Text("Who the work is for"))
            }

            Section {
                LabeledContent("Photo") {
                    HStack {
                        if value.image != nil {
                            Button("Remove") { project.wrappedValue.image = nil }
                        }
                        Button(value.image == nil ? "Choose…" : "Replace…") { choosePhoto(project) }
                    }
                }
                TextField("Emoji or letter",
                          text: Binding(get: { project.wrappedValue.icon ?? "" },
                                        set: { project.wrappedValue.icon = $0.isEmpty ? nil : String($0.prefix(2)) }),
                          prompt: Text(String(value.name.prefix(1)).uppercased()))
                ColorPicker("Color",
                            selection: Binding(get: { Color(hex: project.wrappedValue.color) },
                                               set: { project.wrappedValue.color = $0.hexString }),
                            supportsOpacity: false)
            } header: {
                Text("Icon")
            } footer: {
                Text("Shown beside the project's name throughout Worklog and in the menu bar. A photo is used if there is one; otherwise the emoji or letter on the project's color.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Paid work", isOn: project.paid)
                if value.paid {
                    TextField("Hourly rate", value: project.rate, format: .number, prompt: Text("Default"))
                }
            } header: {
                Text("Billing")
            } footer: {
                Text(value.paid
                     ? "Leave the rate empty to use the default rate, \(defaultRate)."
                     : "A personal project: its time is tracked and shown in reports, but it is never billed and adds nothing to what you are owed.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Repository folder") {
                    HStack {
                        Text(value.repoPath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "None")
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        if value.repoPath != nil {
                            Button("Clear") { project.wrappedValue.repoPath = nil }
                        }
                        Button("Choose…") { chooseRepo(project) }
                    }
                }
                TextField("Keywords", text: $keywordText, prompt: Text("Site, app or folder names, separated by commas"))
                    .onChange(of: keywordText) { _, new in
                        let words = new.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        if words != project.wrappedValue.keywords { project.wrappedValue.keywords = words }
                    }
                if !value.matchTerms.isEmpty {
                    LabeledContent("Recognised by", value: value.matchTerms.joined(separator: ", "))
                }
            } header: {
                Text("Recognising this project")
            } footer: {
                Text("When these words show up in window titles or page addresses, Worklog suggests this project. It never switches by itself. Commit messages from the repository folder are used when drafting notes.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Default project") {
                    if isDefault {
                        Text("This is the default").foregroundStyle(.secondary)
                    } else {
                        Button("Make Default") { model.settings.defaultProjectID = value.id }
                            .disabled(value.archived)
                    }
                }
                Toggle("Archived", isOn: project.archived)
                    .disabled(isDefault || (!value.archived && model.activeProjects.count <= 1))
            } header: {
                Text("Status")
            } footer: {
                Text("The default project gets any time that was recorded without a project. Archiving hides a project from menus and keeps its recorded time. The default project can't be archived.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func choosePhoto(_ project: Binding<Project>) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url,
           let name = ProjectImages.save(from: url, projectID: project.wrappedValue.id) {
            project.wrappedValue.image = name
        }
    }

    private func chooseRepo(_ project: Binding<Project>) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { project.wrappedValue.repoPath = url.path }
    }
}

private struct PermissionRow: View {
    @Environment(AppModel.self) private var model
    let title: String
    let detail: String
    let granted: Bool
    let kind: Permissions.Kind
    let pane: Permissions.Pane

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Label("Granted", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Text("Not granted").foregroundStyle(.secondary)
            }
            Button(granted ? "Open Settings" : "Grant…") {
                if !granted { model.requestPermission(kind) }
                // Automation has nothing to show in System Settings until Worklog has asked once.
                if granted || kind != .automation { Permissions.open(pane) }
            }
        }
    }
}
