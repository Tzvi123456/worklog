import Foundation

/// An overlay on one automatic session, keyed by the session's automatic start ("anchor").
public struct SessionEdit: Codable, Equatable, Sendable {
    public var title: String?
    public var projectID: String?
    public var billable: Bool?
    public var invoiced: Bool?
    public var notWork: Bool?
    public var start: Date?
    public var end: Date?
    /// Hidden from the timeline and all totals. The raw samples stay, so it can be restored.
    public var deleted: Bool?

    public init() {}

    public var isEmpty: Bool {
        title == nil && projectID == nil && billable == nil && invoiced == nil && notWork == nil && start == nil
            && end == nil && deleted == nil
    }
    /// Whether this edit changes what the session *is* (shown as the "Edited" badge).
    public var changesContent: Bool { title != nil || projectID != nil || start != nil || end != nil }
}

public struct ManualEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var start: Date
    public var end: Date
    public var title: String
    public var projectID: String
    public var billable: Bool
    public var invoiced: Bool

    public init(id: String = UUID().uuidString.lowercased(), start: Date, end: Date, title: String,
                projectID: String, billable: Bool = true, invoiced: Bool = false) {
        self.id = id; self.start = start; self.end = end; self.title = title
        self.projectID = projectID; self.billable = billable; self.invoiced = invoiced
    }
}

/// Money received from a client, recorded by hand in Reports.
public struct Payment: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var date: Date
    public var amount: Double
    /// nil = not tied to one project.
    public var projectID: String?
    public var note: String

    public init(id: String = UUID().uuidString.lowercased(), date: Date, amount: Double, projectID: String? = nil, note: String = "") {
        self.id = id; self.date = date; self.amount = amount; self.projectID = projectID; self.note = note
    }
}

/// Everything the user has changed. Raw logs stay untouched; these are applied when building the view.
public struct Entries: Codable, Equatable, Sendable {
    /// Keyed by anchor (epoch seconds as a string).
    public var edits: [String: SessionEdit] = [:]
    public var manual: [ManualEntry] = []
    /// User-added split points.
    public var splits: [Date] = []
    public var payments: [Payment] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        edits = try c.decodeIfPresent([String: SessionEdit].self, forKey: .edits) ?? [:]
        manual = try c.decodeIfPresent([ManualEntry].self, forKey: .manual) ?? []
        splits = try c.decodeIfPresent([Date].self, forKey: .splits) ?? []
        payments = try c.decodeIfPresent([Payment].self, forKey: .payments) ?? []
    }

    public static func key(_ anchor: Date) -> String { String(Int(anchor.timeIntervalSince1970.rounded())) }

    public func edit(for anchor: Date) -> SessionEdit? { edits[Self.key(anchor)] }

    public mutating func update(_ anchor: Date, _ change: (inout SessionEdit) -> Void) {
        let k = Self.key(anchor)
        var e = edits[k] ?? SessionEdit()
        change(&e)
        edits[k] = e.isEmpty ? nil : e
    }

    public static func load() -> Entries { JSONFile.load(Entries.self, from: Paths.entries) ?? Entries() }
    public func save() { JSONFile.save(self, to: Paths.entries) }
}
