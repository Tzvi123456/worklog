import Foundation

public struct Project: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var client: String
    /// `#RRGGBB`
    public var color: String
    /// nil = use the default hourly rate.
    public var rate: Double?
    public var archived: Bool
    /// An emoji or a letter shown for this job instead of the colour dot.
    public var icon: String?
    /// File name of a picture in the data folder's project-images/, shown instead of the icon.
    public var image: String?
    /// This job's repository folder. Its commit messages feed note drafts and its folder name counts as a keyword.
    public var repoPath: String?
    /// Words that point to this job when they show up in a window title, page address or app name.
    public var keywords: [String]
    /// False for a personal project: its time is tracked like any other but is never billed
    /// (its sessions are non-billable unless one is marked billable by hand).
    public var paid: Bool

    public init(id: String = UUID().uuidString.lowercased(), name: String, client: String = "",
                color: String = "#5E81AC", rate: Double? = nil, archived: Bool = false,
                icon: String? = nil, image: String? = nil, repoPath: String? = nil, keywords: [String] = [],
                paid: Bool = true) {
        self.id = id; self.name = name; self.client = client; self.color = color; self.rate = rate; self.archived = archived
        self.icon = icon; self.image = image; self.repoPath = repoPath; self.keywords = keywords; self.paid = paid
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Project"
        client = try c.decodeIfPresent(String.self, forKey: .client) ?? ""
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? "#5E81AC"
        rate = try c.decodeIfPresent(Double.self, forKey: .rate)
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        image = try c.decodeIfPresent(String.self, forKey: .image)
        repoPath = try c.decodeIfPresent(String.self, forKey: .repoPath)
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? []
        paid = try c.decodeIfPresent(Bool.self, forKey: .paid) ?? true
    }

    /// Muted tones that sit together in light and dark mode.
    public static let palette = ["#5E81AC", "#4F9D94", "#8FA35A", "#D0A548", "#B5677F", "#8D74B8", "#B8926A", "#7A8794"]

    /// Reserved id for time recorded before a job was chosen. It is never one of the user's projects.
    public static let unassignedID = "unassigned"
    /// How "no project yet" is shown.
    public static let unassigned = Project(id: unassignedID, name: "No project yet", color: "#9A9A9A")

    /// Reserved id for "not working": the user said this time is not for any project. It is recorded
    /// only as active time in an app (no window titles, addresses or screenshots) and is counted
    /// nowhere, but it can be moved to a project afterwards. It is never one of the user's projects.
    public static let offID = "off"
    /// How "not working" is shown.
    public static let off = Project(id: offID, name: "Not working", color: "#9A9A9A")

    /// The lower-cased words that point to this job: its keywords plus its repository's folder name.
    /// Words shorter than three letters are ignored, so a stray letter can't match everything.
    public var matchTerms: [String] {
        var terms = keywords
        if let repo = repoPath, !repo.isEmpty { terms.append((repo as NSString).lastPathComponent) }
        var seen = Set<String>()
        var out: [String] = []
        for term in terms {
            let t = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if t.count >= 3, seen.insert(t).inserted { out.append(t) }
        }
        return out
    }
}

/// Settings, kept in settings.json. The app and the agent helper both read and write them.
public struct WorklogSettings: Codable, Equatable, Sendable {
    public var idleThresholdMinutes: Int = 10
    public var captureWindowTitles: Bool = true
    public var captureBrowserTabs: Bool = false
    public var screenshotsEnabled: Bool = false
    public var screenshotIntervalMinutes: Int = 5
    public var screenshotRetentionDays: Int = 60
    public var excludedApps: [String] = WorklogSettings.defaultExcludedApps

    public var userName: String = ""
    public var defaultRate: Double = 0
    public var currency: String = Locale.current.currency?.identifier ?? "USD"
    /// 0 (none), 6 or 15.
    public var roundingMinutes: Int = 0

    public var projects: [Project] = [Project(id: "default", name: "My Project")]
    public var defaultProjectID: String = "default"
    public var currentProjectID: String = "default"

    public var pausedUntil: Date?
    public var pausedIndefinitely: Bool = false

    public var onboardingDone: Bool = false

    /// Lets a local AI agent connect through the bundled MCP server. Off until turned on in Settings.
    public var mcpEnabled: Bool = false
    /// The agent can read but every write tool is refused.
    public var mcpReadOnly: Bool = false
    /// Separate switch: screenshots can show private or other clients' information.
    public var mcpScreenshots: Bool = false
    /// When on, "Suggest note" may send an entry's evidence to the Anthropic API (after showing it).
    public var llmNotesEnabled: Bool = false
    public var llmModel: String = "claude-opus-5-5"
    /// "Suggest" drafts with Apple's on-device model (Apple Intelligence) when the Mac has it.
    /// Nothing leaves the Mac, so it is on unless the user turns it off.
    public var onDeviceNotes: Bool = true
    /// Words the tool-name check should not flag in customer notes.
    public var toolNameExceptions: [String] = []

    /// With two or more jobs: after a break, new time is held as "no job yet" and Worklog asks which job it is.
    public var askWhichJob: Bool = true
    /// Ask after a break even when there is only one project, for a Mac that is also used for
    /// other things: the answer is then that project or "not working".
    public var askWithOneProject: Bool = false
    /// How long a break has to be before Worklog asks again.
    public var askAfterMinutes: Int = 30
    /// Offer to switch when what is on screen points to another job. Never switches by itself.
    public var suggestSwitch: Bool = true
    /// The job that was current before Worklog started waiting for an answer.
    public var lastJobID: String?
    /// When the user last said which project they are on (answered the question, or switched by
    /// hand). It counts as activity, like keyboard or mouse input: the log only shows that the user
    /// is back once the recorder's next sample has recorded it, so without this an answer would be
    /// followed by the same question again.
    public var projectChosenAt: Date?

    public static let defaultExcludedApps = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.apple.keychainaccess",
        "com.apple.MobileSMS", "com.apple.systempreferences",
    ]

    public init() {}

    public init(from decoder: Decoder) throws {
        let d = WorklogSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        idleThresholdMinutes = try c.decodeIfPresent(Int.self, forKey: .idleThresholdMinutes) ?? d.idleThresholdMinutes
        captureWindowTitles = try c.decodeIfPresent(Bool.self, forKey: .captureWindowTitles) ?? d.captureWindowTitles
        captureBrowserTabs = try c.decodeIfPresent(Bool.self, forKey: .captureBrowserTabs) ?? d.captureBrowserTabs
        screenshotsEnabled = try c.decodeIfPresent(Bool.self, forKey: .screenshotsEnabled) ?? d.screenshotsEnabled
        screenshotIntervalMinutes = try c.decodeIfPresent(Int.self, forKey: .screenshotIntervalMinutes) ?? d.screenshotIntervalMinutes
        screenshotRetentionDays = try c.decodeIfPresent(Int.self, forKey: .screenshotRetentionDays) ?? d.screenshotRetentionDays
        excludedApps = try c.decodeIfPresent([String].self, forKey: .excludedApps) ?? d.excludedApps
        userName = try c.decodeIfPresent(String.self, forKey: .userName) ?? d.userName
        defaultRate = try c.decodeIfPresent(Double.self, forKey: .defaultRate) ?? d.defaultRate
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? d.currency
        roundingMinutes = try c.decodeIfPresent(Int.self, forKey: .roundingMinutes) ?? d.roundingMinutes
        projects = try c.decodeIfPresent([Project].self, forKey: .projects) ?? d.projects
        defaultProjectID = try c.decodeIfPresent(String.self, forKey: .defaultProjectID) ?? d.defaultProjectID
        currentProjectID = try c.decodeIfPresent(String.self, forKey: .currentProjectID) ?? d.currentProjectID
        pausedUntil = try c.decodeIfPresent(Date.self, forKey: .pausedUntil)
        pausedIndefinitely = try c.decodeIfPresent(Bool.self, forKey: .pausedIndefinitely) ?? false
        onboardingDone = try c.decodeIfPresent(Bool.self, forKey: .onboardingDone) ?? false
        mcpEnabled = try c.decodeIfPresent(Bool.self, forKey: .mcpEnabled) ?? false
        mcpReadOnly = try c.decodeIfPresent(Bool.self, forKey: .mcpReadOnly) ?? false
        mcpScreenshots = try c.decodeIfPresent(Bool.self, forKey: .mcpScreenshots) ?? false
        llmNotesEnabled = try c.decodeIfPresent(Bool.self, forKey: .llmNotesEnabled) ?? false
        llmModel = try c.decodeIfPresent(String.self, forKey: .llmModel) ?? d.llmModel
        onDeviceNotes = try c.decodeIfPresent(Bool.self, forKey: .onDeviceNotes) ?? d.onDeviceNotes
        toolNameExceptions = try c.decodeIfPresent([String].self, forKey: .toolNameExceptions) ?? []
        askWhichJob = try c.decodeIfPresent(Bool.self, forKey: .askWhichJob) ?? d.askWhichJob
        askWithOneProject = try c.decodeIfPresent(Bool.self, forKey: .askWithOneProject) ?? false
        askAfterMinutes = try c.decodeIfPresent(Int.self, forKey: .askAfterMinutes) ?? d.askAfterMinutes
        suggestSwitch = try c.decodeIfPresent(Bool.self, forKey: .suggestSwitch) ?? d.suggestSwitch
        lastJobID = try c.decodeIfPresent(String.self, forKey: .lastJobID)
        projectChosenAt = try c.decodeIfPresent(Date.self, forKey: .projectChosenAt)
        normalize()
    }

    /// Guarantees at least one project and valid default/current IDs.
    public mutating func normalize() {
        if projects.isEmpty { projects = [Project(id: "default", name: "My Project")] }
        if !projects.contains(where: { $0.id == defaultProjectID && !$0.archived }) {
            defaultProjectID = (projects.first(where: { !$0.archived }) ?? projects[0]).id
        }
        if currentProjectID == Project.unassignedID {
            // "No project yet" only makes sense while there is a question to ask.
            if !asksWhichProject {
                let last = lastJobID.flatMap { id in
                    id == Project.offID || projects.contains(where: { $0.id == id && !$0.archived }) ? id : nil
                }
                currentProjectID = last ?? defaultProjectID
            }
        } else if currentProjectID != Project.offID, !projects.contains(where: { $0.id == currentProjectID && !$0.archived }) {
            currentProjectID = defaultProjectID
        }
        askAfterMinutes = min(max(askAfterMinutes, 5), 480)
        idleThresholdMinutes = min(max(idleThresholdMinutes, 1), 120)
        screenshotIntervalMinutes = min(max(screenshotIntervalMinutes, 1), 120)
        screenshotRetentionDays = min(max(screenshotRetentionDays, 1), 3650)
    }

    /// The setting on its own: ask after every break. There has to be more than one project, or the
    /// user asked to be asked anyway.
    public var asksAfterEveryBreak: Bool { askWhichJob && (activeProjects.count > 1 || askWithOneProject) }

    /// Whether there is a question to ask now: the setting says so, or the user is "not working".
    /// Coming back from "not working" always asks, whatever the setting, so that work is never
    /// left out because nobody switched back.
    public var asksWhichProject: Bool {
        asksAfterEveryBreak || currentProjectID == Project.offID
            || (currentProjectID == Project.unassignedID && lastJobID == Project.offID)
    }

    /// The personal projects: their time is never billed unless marked billable by hand.
    public var unpaidProjectIDs: Set<String> { Set(projects.filter { !$0.paid }.map(\.id)) }

    public func isPaused(at now: Date = Date()) -> Bool {
        if pausedIndefinitely { return true }
        if let until = pausedUntil { return until > now }
        return false
    }

    public var activeProjects: [Project] { projects.filter { !$0.archived } }
    public func project(_ id: String) -> Project? { projects.first { $0.id == id } }
    public func rate(for projectID: String) -> Double { project(projectID)?.rate ?? defaultRate }

    public static func load() -> WorklogSettings {
        JSONFile.load(WorklogSettings.self, from: Paths.settings) ?? WorklogSettings()
    }

    public func save() { JSONFile.save(self, to: Paths.settings) }
}
