import Foundation
import WorklogCore

/// Reads raw logs off the main thread and caches parsed days.
/// A cached day is reused until its file changes size or modification date (so today's cache
/// is invalidated when the recorder appends a line).
actor LogStore {
    private struct CachedDay {
        var size: Int64
        var modified: Date
        var samples: [Sample]
        var lastUsed: Int
    }

    private var cache: [String: CachedDay] = [:]
    private var clock = 0
    private let maxCachedDays = 100

    private func stat(_ day: String) -> (size: Int64, modified: Date)? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: Paths.logFile(day: day).path),
              let size = (attrs[.size] as? NSNumber)?.int64Value, let modified = attrs[.modificationDate] as? Date
        else { return nil }
        return (size, modified)
    }

    private func samples(day: String) -> [Sample] {
        clock += 1
        guard let info = stat(day) else { cache[day] = nil; return [] }
        if var hit = cache[day], hit.size == info.size, hit.modified == info.modified {
            hit.lastUsed = clock
            cache[day] = hit
            return hit.samples
        }
        let samples = LogReader.read(day: day)
        cache[day] = CachedDay(size: info.size, modified: info.modified, samples: samples, lastUsed: clock)
        return samples
    }

    /// The oldest day that has a log, e.g. "2026-11-02".
    func earliestDay() -> String? {
        ((try? FileManager.default.contentsOfDirectory(atPath: Paths.logs.path)) ?? [])
            .filter { $0.hasSuffix(".jsonl") }.map { String($0.dropLast(6)) }.min()
    }

    /// Samples from `since` until now (today's log, and yesterday's when that stretch crosses midnight).
    func samples(since: Date) -> [Sample] {
        let today = Timestamp.day(Date())
        let first = Timestamp.day(since)
        var all: [Sample] = []
        if first != today { all.append(contentsOf: samples(day: first)) }
        all.append(contentsOf: samples(day: today))
        return all.filter { $0.t >= since }
    }

    /// Size of today's log — lets the viewer notice new samples cheaply.
    func todaySignature() -> Int64 { stat(Timestamp.day(Date()))?.size ?? 0 }

    /// Sessions that start in `[from, to)`. Only the log files covering that range (plus a day of
    /// padding for midnight crossings) are read.
    func sessions(from: Date, to: Date, settings: WorklogSettings, entries: Entries) -> [WorkSession] {
        let cal = Calendar.current
        var day = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: from)) ?? from
        let last = cal.date(byAdding: .day, value: 1, to: to) ?? to
        var all: [Sample] = []
        while day <= last {
            all.append(contentsOf: samples(day: Timestamp.day(day)))
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        if cache.count > maxCachedDays {
            for key in cache.sorted(by: { $0.value.lastUsed < $1.value.lastUsed }).prefix(cache.count - maxCachedDays).map(\.key) {
                cache[key] = nil
            }
        }
        let known = Set(settings.projects.map(\.id))
        let resolver = StampedProjectResolver(knownProjects: known, defaultProjectID: settings.defaultProjectID)
        let raw = SessionBuilder.build(samples: all, threshold: Double(settings.idleThresholdMinutes) * 60,
                                       resolver: resolver, splits: entries.splits, calendar: cal)
        return SessionOverlay.apply(raw: raw, entries: entries, defaultProjectID: settings.defaultProjectID, knownProjects: known,
                                    unpaidProjects: settings.unpaidProjectIDs)
            .filter { $0.start >= from && $0.start < to }
    }
}
