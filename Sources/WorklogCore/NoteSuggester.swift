import Foundation

/// What a customer note can be drafted from. Everything here comes from the entry's own activity.
public struct NoteEvidence: Equatable, Sendable {
    public struct Activity: Equatable, Sendable {
        /// Window or page title with app names removed.
        public var subject: String
        public var minutes: Int
    }

    public var activities: [Activity] = []
    /// Web hosts visited (only when browser-tab capture is on).
    public var hosts: [String] = []
    /// Commit subjects made during the entry, from the repository chosen in Settings.
    public var commits: [String] = []
    /// Recent customer notes for the same project, newest first.
    public var earlierNotes: [String] = []
    /// App names seen, used only to keep them out of the draft.
    public var appNames: Set<String> = []
}

public enum NoteSuggester {
    static let separators = [" — ", " – ", " - ", " | ", " · ", " • "]
    static let noise: Set<String> = ["untitled", "new tab", "start page", "favorites", "home", "loading…", "loading...", ""]

    /// A window title with app names and filler removed, e.g. "README.md — project-name".
    public static func subject(from title: String, apps: Set<String>, ignoring: Set<String>) -> String {
        var parts = [title]
        for sep in separators { parts = parts.flatMap { $0.components(separatedBy: sep) } }
        let kept = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { part in
            if noise.contains(part.lowercased()) { return false }
            if apps.contains(where: { $0.caseInsensitiveCompare(part) == .orderedSame }) { return false }
            // A part that is nothing but a tool name ("Visual Studio Code", "Google Chrome").
            let names = ToolNames.find(in: "x " + part, extra: apps, ignoring: ignoring)
            return !names.contains { $0.caseInsensitiveCompare(part) == .orderedSame }
        }
        return kept.joined(separator: " — ")
    }

    public static func evidence(for entry: TimesheetEntry, state: WorklogState, includeCommits: Bool = true) -> NoteEvidence {
        var ev = NoteEvidence()
        let ignoring = ToolNames.exceptions(state.settings)
        var minutes: [String: Int] = [:]
        var hosts: [String: Int] = [:]
        for session in entry.sessions {
            if session.isManual || session.customTitle != nil {
                minutes[session.title, default: 0] += Int(session.duration / 60)
            }
            for s in session.samples where s.isActive {
                if let n = s.appName { ev.appNames.insert(n) }
                if let host = s.url.flatMap({ URL(string: $0)?.host }) { hosts[host, default: 0] += 1 }
            }
        }
        for session in entry.sessions {
            for s in session.samples where s.isActive {
                guard let win = s.win else { continue }
                let subject = subject(from: win, apps: ev.appNames, ignoring: ignoring)
                if !subject.isEmpty { minutes[subject, default: 0] += 1 }
            }
        }
        ev.activities = minutes.map { NoteEvidence.Activity(subject: $0.key, minutes: $0.value) }
            .sorted { ($0.minutes, $1.subject) > ($1.minutes, $0.subject) }.prefix(25).map { $0 }
        ev.hosts = hosts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(10).map(\.key)
        ev.earlierNotes = state.timesheet.notes
            .compactMap { id, note -> (String, String)? in
                guard let key = EntryKey(id: id), key.projectID == entry.projectID, key.day < entry.day,
                      let text = note.customerNote, !text.isEmpty else { return nil }
                return (key.day, text)
            }
            .sorted { $0.0 > $1.0 }.prefix(5).map(\.1)
        // Commit messages come from the project's own repository folder (Settings → Projects).
        if includeCommits, let repo = state.settings.project(entry.projectID)?.repoPath, !repo.isEmpty {
            ev.commits = commits(in: repo, from: entry.start, to: entry.end)
        }
        return ev
    }

    /// Commit subjects between two times, read locally with `git log` (no network).
    public static func commits(in repo: String, from: Date, to: Date) -> [String] {
        guard FileManager.default.fileExists(atPath: repo + "/.git") else { return [] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", repo, "log", "--no-merges", "--since=@\(Int(from.timeIntervalSince1970))",
                       "--until=@\(Int(to.timeIntervalSince1970))", "--pretty=%s", "--max-count=20"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).reversed()
    }

    private static func sentence(_ s: String) -> String {
        let t = s.trimmingCharacters(in: CharacterSet(charactersIn: " .;,"))
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    private static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        default: items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
        }
    }

    /// A rough draft made on this Mac, with no network. Commit subjects when there are any,
    /// otherwise the main things that were on screen. Never contains app or tool names.
    public static func localDraft(_ ev: NoteEvidence, settings: WorklogSettings) -> String {
        let ignoring = ToolNames.exceptions(settings)
        var draft: String
        if !ev.commits.isEmpty {
            draft = ev.commits.prefix(4).map(sentence).joined(separator: "; ") + "."
        } else {
            let top = ev.activities.filter { $0.minutes >= 2 }.prefix(3).map(\.subject)
            let subjects = top.isEmpty ? ev.activities.prefix(2).map(\.subject) : Array(top)
            guard !subjects.isEmpty else { return "" }
            draft = "Worked on " + list(subjects) + "."
        }
        return ToolNames.scrub(draft, extra: ev.appNames, ignoring: ignoring)
    }

    public static let instructions = """
        Write a timesheet note for a client. Plain English, past tense, one or two sentences, about the \
        outcome or the work done for the customer. Do not mention any app, tool, website or AI assistant \
        (for example Code, Safari, Chrome, Claude, Gemini, Figma, Terminal, GitHub). Do not mention time \
        spent. Do not invent work that the evidence does not show. Reply with the note only.
        """

    /// For Apple's small on-device model, which needs firmer rules than a large model: it tends to
    /// add filler ("as requested", "successfully") that the evidence doesn't show.
    public static let onDeviceInstructions = """
        You write one timesheet note that a client will read: a single sentence in plain English, past \
        tense, at most 25 words, starting with a capital letter and ending with a full stop. \
        Base it only on the evidence you are given and cover its two or three main items. Rewrite them \
        as plain words: leave out symbols, dashes, file names, "Re:", numbers in brackets and words \
        like "host", "inbox", "screen" or "pull request". Never add an action, detail, reason or result \
        that the evidence does not state. Do not name any app, tool, website or AI assistant, and do \
        not mention time. Reply with the note only, no quotes.

        Two examples from an unrelated client, to show the form only (never reuse their words):
        Evidence "Fix typo on menu page", "Add gluten-free tag" gives: Fixed a typo on the menu page and added a gluten-free tag.
        Evidence "Spring catalogue – draft", "Supplier prices (3)" gives: Worked on the spring catalogue draft and supplier prices.
        """

    /// The evidence for the on-device model: what was worked on, without dates or durations.
    /// Returns nil when there is too little to write from.
    public static func onDevicePrompt(_ ev: NoteEvidence) -> String? {
        var lines: [String] = []
        if !ev.commits.isEmpty {
            lines.append("Changes made:")
            lines += ev.commits.prefix(10).map { "- " + $0 }
        }
        let shown = ev.activities.filter { $0.minutes >= 2 }.prefix(12)
        let activities = shown.isEmpty ? ev.activities.prefix(4) : shown
        if !activities.isEmpty {
            lines.append("What was on screen, most time first:")
            lines += activities.map { "- " + $0.subject }
        }
        guard !lines.isEmpty else { return nil }
        if !ev.earlierNotes.isEmpty {
            lines.append("Earlier notes for this client, for tone only:")
            lines += ev.earlierNotes.prefix(3).map { "- " + $0 }
        }
        lines.append("")
        lines.append("Write the note.")
        return lines.joined(separator: "\n")
    }

    /// Words from the examples in `onDeviceInstructions`. With too little evidence the small model
    /// sometimes repeats an example; such a reply is thrown away.
    static let exampleWords = ["menu page", "gluten", "catalogue", "supplier"]

    /// Whether a reply is about this entry rather than an echo of the instructions' examples.
    public static func isUsable(_ draft: String, prompt: String) -> Bool {
        let d = draft.lowercased(), p = prompt.lowercased()
        return !draft.isEmpty && !exampleWords.contains { d.contains($0) && !p.contains($0) }
    }

    /// Tidies a model's reply into a note: one paragraph, no wrapping quotes or "Note:" label,
    /// no app or tool names, ending with a full stop.
    public static func cleanDraft(_ reply: String, appNames: Set<String>, settings: WorklogSettings) -> String {
        var t = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        for label in ["Note:", "Timesheet note:", "Customer note:"] where t.lowercased().hasPrefix(label.lowercased()) {
            t = String(t.dropFirst(label.count)).trimmingCharacters(in: .whitespaces)
        }
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’ "))
        t = t.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        t = ToolNames.scrub(t, extra: appNames, ignoring: ToolNames.exceptions(settings))
        if let last = t.last, !".!?".contains(last) { t += "." }
        return t
    }

    /// The exact text sent to the model when the optional Claude drafting is used.
    public static func prompt(_ ev: NoteEvidence, entry: TimesheetEntry, project: Project?) -> String {
        var lines = [instructions, "", "Project: \(project?.name ?? entry.projectID)", "Client: \(project?.client ?? "")",
                     "Date: \(entry.day)", "Time worked: \(ReportMath.hm(entry.seconds))", ""]
        if !ev.commits.isEmpty {
            lines.append("Commit messages:")
            lines += ev.commits.map { "- " + $0 }
            lines.append("")
        }
        if !ev.activities.isEmpty {
            lines.append("Window and page titles (minutes on screen):")
            lines += ev.activities.prefix(20).map { "- \($0.subject) (\($0.minutes))" }
            lines.append("")
        }
        if !ev.hosts.isEmpty { lines.append("Websites: " + ev.hosts.joined(separator: ", ")); lines.append("") }
        if !ev.earlierNotes.isEmpty {
            lines.append("Earlier notes for this project (for tone, not content):")
            lines += ev.earlierNotes.map { "- " + $0 }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
