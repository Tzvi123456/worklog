import Foundation

// Safe, logged writes to the small JSON files (entries, timesheet, settings).
//
// Two processes can change these files: the viewer app and the MCP server. Both go through
// `Store`, which takes a file lock, re-reads what is on disk, applies only the fields that
// changed, and appends a record of the change to `changes.jsonl`. Nothing here ever touches
// the raw logs.

extension Paths {
    /// Customer/internal notes and entry groupings.
    public static var timesheet: URL { root.appendingPathComponent("timesheet.json") }
    /// Append-only history of changes made by the app and by MCP clients.
    public static var changes: URL { root.appendingPathComponent("changes.jsonl") }
    public static var lock: URL { root.appendingPathComponent(".lock") }
    public static var exports: URL { root.appendingPathComponent("exports", isDirectory: true) }
    /// Pictures chosen for projects.
    public static var projectImages: URL { root.appendingPathComponent("project-images", isDirectory: true) }
}

/// A JSON value. Used for diffs, the change log and the agent (MCP) interface.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n):
            if n == n.rounded(), abs(n) < 9e15 { try c.encode(Int64(n)) } else { try c.encode(n) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    public var boolValue: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var numberValue: Double? { if case .number(let n) = self { return n }; return nil }
    public var intValue: Int? { numberValue.map { Int($0) } }
    public var arrayValue: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    public var objectValue: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }

    /// Any Codable value as a JSON tree (dates as ISO 8601, like the files on disk).
    public static func from<T: Encodable>(_ value: T) -> JSONValue {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value),
              let tree = try? JSONDecoder().decode(JSONValue.self, from: data) else { return .null }
        return tree
    }

    public func decode<T: Decodable>(_ type: T.Type) -> T? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    public func text(pretty: Bool = false) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
    public init(nilLiteral: ()) { self = .null }
}

public enum DataFile: String, Codable, Sendable, CaseIterable {
    case entries, timesheet, settings
}

/// One field that changed: `path` leads through nested objects; nil means "not present".
public struct FieldChange: Codable, Equatable, Sendable {
    public var file: DataFile
    public var path: [String]
    public var before: JSONValue?
    public var after: JSONValue?

    public init(file: DataFile, path: [String], before: JSONValue?, after: JSONValue?) {
        self.file = file; self.path = path; self.before = before; self.after = after
    }
}

public enum JSONDiff {
    /// Field-level differences. Objects are compared key by key; arrays and scalars as a whole.
    public static func diff(_ a: JSONValue?, _ b: JSONValue?, file: DataFile, path: [String] = []) -> [FieldChange] {
        if a == b { return [] }
        // A missing object is compared like an empty one, so adding the first note on an entry is
        // reported as "customerNote: nothing → text" rather than as a whole new object.
        var x: [String: JSONValue]?, y: [String: JSONValue]?
        switch (a, b) {
        case (.object(let l)?, .object(let r)?): x = l; y = r
        case (nil, .object(let r)?) where !r.isEmpty && !path.isEmpty: x = [:]; y = r
        case (.object(let l)?, nil) where !l.isEmpty && !path.isEmpty: x = l; y = [:]
        default: break
        }
        if let x, let y {
            return Set(x.keys).union(y.keys).sorted().flatMap { diff(x[$0], y[$0], file: file, path: path + [$0]) }
        }
        return [FieldChange(file: file, path: path, before: a, after: b)]
    }

    public static func value(at path: [String], in root: JSONValue?) -> JSONValue? {
        var cur = root
        for key in path { cur = cur?[key] }
        return cur
    }

    public static func set(_ value: JSONValue?, at path: [String], in root: JSONValue?) -> JSONValue? {
        guard let key = path.first else { return value }
        var object = root?.objectValue ?? [:]
        let rest = Array(path.dropFirst())
        var child = set(value, at: rest, in: object[key])
        // Taking the last field out of a nested object removes the object too.
        if value == nil, !rest.isEmpty, child?.objectValue?.isEmpty == true { child = nil }
        object[key] = child
        return .object(object)
    }

    /// Applies changes (or, with `reverse`, takes them back).
    public static func apply(_ changes: [FieldChange], to root: JSONValue, reverse: Bool = false) -> JSONValue {
        var out: JSONValue? = root
        for c in changes { out = set(reverse ? c.before : c.after, at: c.path, in: out) }
        return out ?? .object([:])
    }
}

public enum FileLock {
    /// Runs `body` while holding an exclusive lock shared by the app and the MCP server.
    public static func with<T>(_ body: () throws -> T) rethrows -> T {
        try? FileManager.default.createDirectory(at: Paths.root, withIntermediateDirectories: true)
        let fd = open(Paths.lock.path, O_CREAT | O_RDWR, 0o644)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer { if fd >= 0 { flock(fd, LOCK_UN); close(fd) } }
        return try body()
    }
}

/// One line of `changes.jsonl`.
public struct ChangeRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var time: Date
    /// "app" or "mcp".
    public var source: String
    /// What made the change: an MCP tool name, or "edit" for changes made in the app.
    public var tool: String
    public var arguments: JSONValue?
    public var changes: [FieldChange]
    /// Set on an undo record: the id of the change it took back.
    public var reverts: String?

    public init(id: String = "chg-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12), time: Date = Date(), source: String,
                tool: String, arguments: JSONValue? = nil, changes: [FieldChange], reverts: String? = nil) {
        self.id = id; self.time = time; self.source = source; self.tool = tool
        self.arguments = arguments; self.changes = changes; self.reverts = reverts
    }
}

public enum ChangeLog {
    public static func append(_ record: ChangeRecord) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var data = try? encoder.encode(record) else { return }
        data.append(0x0A)
        let fd = open(Paths.changes.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    public static func parse(_ data: Data) -> [ChangeRecord] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: 0x0A, omittingEmptySubsequences: true).compactMap {
            try? decoder.decode(ChangeRecord.self, from: Data($0))
        }
    }

    public static func readAll() -> [ChangeRecord] {
        (try? Data(contentsOf: Paths.changes)).map(parse) ?? []
    }
}

/// Everything the user can change, as loaded from disk.
public struct WorklogState: Equatable, Sendable {
    public var settings: WorklogSettings
    public var entries: Entries
    public var timesheet: TimesheetStore

    public init(settings: WorklogSettings = WorklogSettings(), entries: Entries = Entries(), timesheet: TimesheetStore = TimesheetStore()) {
        self.settings = settings; self.entries = entries; self.timesheet = timesheet
    }

    public static func load() -> WorklogState {
        WorklogState(settings: WorklogSettings.load(), entries: Entries.load(), timesheet: TimesheetStore.load())
    }

    public func tree(_ file: DataFile) -> JSONValue {
        switch file {
        case .entries: JSONValue.from(entries)
        case .timesheet: JSONValue.from(timesheet)
        case .settings: JSONValue.from(settings)
        }
    }

    /// Replaces one file's content from a JSON tree. Returns false if the tree doesn't decode.
    public mutating func setTree(_ tree: JSONValue, for file: DataFile) -> Bool {
        switch file {
        case .entries: guard let v = tree.decode(Entries.self) else { return false }; entries = v
        case .timesheet: guard let v = tree.decode(TimesheetStore.self) else { return false }; timesheet = v
        case .settings: guard let v = tree.decode(WorklogSettings.self) else { return false }; settings = v
        }
        return true
    }

    func save(_ file: DataFile) {
        switch file {
        case .entries: entries.save()
        case .timesheet: timesheet.save()
        case .settings: settings.save()
        }
    }
}

public enum Store {
    public struct Outcome: Sendable {
        public var changes: [FieldChange]
        /// nil for a dry run or when nothing changed.
        public var record: ChangeRecord?
        public var state: WorklogState
    }

    /// Loads the current files under the lock, lets `mutate` change a copy, then saves only the
    /// files that differ and logs the field-level changes. With `dryRun` nothing is written.
    public static func transact(source: String, tool: String, arguments: JSONValue? = nil, dryRun: Bool = false,
                                reverts: String? = nil,
                                _ mutate: (inout WorklogState) throws -> Void) rethrows -> Outcome {
        try FileLock.with {
            let before = WorklogState.load()
            var after = before
            try mutate(&after)
            var changes: [FieldChange] = []
            var changed: [DataFile] = []
            for file in DataFile.allCases {
                let d = JSONDiff.diff(before.tree(file), after.tree(file), file: file)
                if !d.isEmpty { changes += d; changed.append(file) }
            }
            guard !dryRun, !changes.isEmpty else { return Outcome(changes: changes, record: nil, state: after) }
            for file in changed { after.save(file) }
            let record = ChangeRecord(source: source, tool: tool, arguments: arguments, changes: changes, reverts: reverts)
            ChangeLog.append(record)
            return Outcome(changes: changes, record: record, state: after)
        }
    }

    /// Used by the app, which edits an in-memory copy: applies just the fields that differ between
    /// `old` and `new` to whatever is on disk now, so a change made meanwhile by an MCP client
    /// is kept. Returns what was saved.
    public static func commit(_ file: DataFile, old: WorklogState, new: WorklogState, log: Bool) -> WorklogState {
        FileLock.with {
            let mine = JSONDiff.diff(old.tree(file), new.tree(file), file: file)
            guard !mine.isEmpty else { return new }
            var disk = WorklogState.load()
            let diskTree = disk.tree(file)
            var result = new
            if diskTree != old.tree(file) {
                // Someone else changed the file since we loaded it: keep their fields, add ours.
                if disk.setTree(JSONDiff.apply(mine, to: diskTree), for: file) {
                    _ = result.setTree(disk.tree(file), for: file)
                }
            }
            result.save(file)
            if log { ChangeLog.append(ChangeRecord(source: "app", tool: "edit", changes: mine)) }
            return result
        }
    }
}
