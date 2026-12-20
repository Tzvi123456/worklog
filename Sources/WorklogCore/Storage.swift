import Foundation

/// Locations of everything Worklog stores. Set `WORKLOG_DIR` to redirect (used for testing).
public enum Paths {
    public static let root: URL = {
        if let override = ProcessInfo.processInfo.environment["WORKLOG_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Worklog", isDirectory: true)
    }()

    /// True when `WORKLOG_DIR` points the app at another data folder.
    public static var isRedirected: Bool { !(ProcessInfo.processInfo.environment["WORKLOG_DIR"] ?? "").isEmpty }

    public static var logs: URL { root.appendingPathComponent("logs", isDirectory: true) }
    public static var screenshots: URL { root.appendingPathComponent("screenshots", isDirectory: true) }
    public static var entries: URL { root.appendingPathComponent("entries.json") }
    public static var settings: URL { root.appendingPathComponent("settings.json") }

    public static func logFile(day: String) -> URL { logs.appendingPathComponent("\(day).jsonl") }
    public static func screenshotDir(day: String) -> URL { screenshots.appendingPathComponent(day, isDirectory: true) }
    public static func screenshot(day: String, name: String) -> URL { screenshotDir(day: day).appendingPathComponent(name) }

    public static func ensureDirectories() {
        let fm = FileManager.default
        try? fm.createDirectory(at: logs, withIntermediateDirectories: true)
        try? fm.createDirectory(at: screenshots, withIntermediateDirectories: true)
    }
}

/// Atomic JSON load/save for the small mutable files (settings, entries, notes).
public enum JSONFile {
    public static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    /// Writes to a temp file and atomically replaces the destination.
    @discardableResult
    public static func save<T: Encodable>(_ value: T, to url: URL) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return false }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try data.write(to: url, options: .atomic); return true } catch { return false }
    }
}
