import Foundation
import Testing
@testable import WorklogCore

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()

/// 2026-11-10 09:00:00 UTC
private let base = Timestamp.parse("2026-11-10T09:00:00Z")!.date
private let resolver = StampedProjectResolver(knownProjects: ["a", "b"], defaultProjectID: "a")

private func sample(_ minute: Double, idle: Int = 5, app: String = "com.x", name: String = "X",
                    win: String? = nil, proj: String? = "a") -> Sample {
    Sample(t: base.addingTimeInterval(minute * 60), tz: 0, idle: idle, app: app, appName: name, win: win, proj: proj)
}

private func build(_ samples: [Sample], threshold: Double = 600, splits: [Date] = []) -> [RawSession] {
    SessionBuilder.build(samples: samples, threshold: threshold, resolver: resolver, splits: splits, calendar: utc)
}

@Suite struct SessionRules {
    @Test func continuousWork() {
        let s = build((0..<30).map { sample(Double($0)) })
        #expect(s.count == 1)
        #expect(s[0].start == base.addingTimeInterval(-5))
        // first activity → last activity (+1 min): 29 min + 1 min
        #expect(s[0].duration == 30 * 60)
        #expect(s[0].samples.count == 30)
    }

    @Test func nineMinuteGapIsBridged() {
        // activity at minutes 0…5, then nothing until minute 14 (gap of 9 min between instants)
        let s = build((0...5).map { sample(Double($0)) } + (14...20).map { sample(Double($0)) })
        #expect(s.count == 1)
        #expect(s[0].duration == 21 * 60)  // the gap counts as worked time
    }

    @Test func idleSamplesInsideBridgedGapStayInSession() {
        // The recorder keeps writing while I read: idle grows, then I come back.
        var samples = (0...5).map { sample(Double($0)) }
        samples += (6...13).map { sample(Double($0), idle: ($0 - 5) * 60 + 5, app: "com.reader", name: "Reader") }
        samples += (14...20).map { sample(Double($0)) }
        let s = build(samples)
        #expect(s.count == 1)
        #expect(s[0].samples.count == 21)
        #expect(s[0].samples.contains { $0.app == "com.reader" })
    }

    @Test func elevenMinuteGapSplits() {
        let s = build((0...5).map { sample(Double($0)) } + (16...20).map { sample(Double($0)) })
        #expect(s.count == 2)
        // first session ends at its last activity (+1 min); the idle time after is not counted
        #expect(s[0].duration == 6 * 60)
        #expect(s[0].end == base.addingTimeInterval(5 * 60 - 5 + 60))
        #expect(s[1].start == base.addingTimeInterval(16 * 60 - 5))
        #expect(s[1].duration == 5 * 60)
    }

    @Test func trailingIdleIsNotCounted() {
        var samples = (0...9).map { sample(Double($0)) }
        samples += (10...40).map { sample(Double($0), idle: ($0 - 9) * 60 + 5) }
        let s = build(samples)
        #expect(s.count == 1)
        #expect(s[0].duration == 10 * 60)
        #expect(s[0].samples.count == 10)
    }

    @Test func singleIsolatedMinute() {
        let s = build([sample(0, idle: 0)])
        #expect(s.count == 1)
        #expect(s[0].duration == 60)
    }

    @Test func onlyIdleSamplesMakeNoSession() {
        #expect(build((0..<10).map { sample(Double($0), idle: 300 + $0 * 60) }).isEmpty)
    }

    @Test func malformedLinesAreSkipped() {
        let good1 = sample(0, win: "A \"quoted\"\ttitle\nwith newline").jsonLine()
        let good2 = sample(1).jsonLine()
        let truncated = String(sample(2).jsonLine().prefix(40))  // power loss mid-write
        let text = [good1, "not json at all", "{\"t\":\"garbage\",\"idle\":1}", "{\"idle\":3}", good2, truncated]
            .joined(separator: "\n")
        let parsed = LogReader.parse(Data(text.utf8))
        #expect(parsed.count == 2)
        #expect(parsed[0].win == "A \"quoted\"\ttitle\nwith newline")
        #expect(parsed[0] == sample(0, win: "A \"quoted\"\ttitle\nwith newline"))
        #expect(build(parsed).count == 1)
    }

    @Test func midnightCrossingIsSplit() {
        // 23:50 → 00:10 the next day
        let start = 14 * 60 + 50.0  // minutes after 09:00
        let s = build((0...20).map { sample(start + Double($0), idle: 0) })
        let midnight = Timestamp.parse("2026-11-11T00:00:00Z")!.date
        #expect(s.count == 2)
        #expect(s[0].end == midnight)
        #expect(s[1].start == midnight)
        #expect(s[1].anchor == midnight)
        #expect(s[0].duration == 10 * 60)
        #expect(s[1].duration == 11 * 60)
        #expect(s[0].samples.count == 10)
        #expect(s[1].samples.count == 11)
    }

    @Test func switchedAwaySamplesMissing() {
        // Fast-user-switched away for 8 minutes: no samples at all, but still within the threshold.
        let bridged = build((0...3).map { sample(Double($0)) } + (11...13).map { sample(Double($0)) })
        #expect(bridged.count == 1)
        #expect(bridged[0].samples.count == 7)
        // Away for 30 minutes: split, and the absence is not counted.
        let split = build((0...3).map { sample(Double($0)) } + (33...35).map { sample(Double($0)) })
        #expect(split.count == 2)
        #expect(split[0].duration == 4 * 60)
        #expect(split[1].duration == 3 * 60)
    }

    @Test func projectChangeStartsNewSession() {
        let s = build((0...4).map { sample(Double($0), proj: "a") } + (5...9).map { sample(Double($0), proj: "b") })
        #expect(s.count == 2)
        #expect(s[0].projectID == "a")
        #expect(s[1].projectID == "b")
        #expect(s[0].end == s[1].start)  // no time lost or double counted
        #expect(s[0].duration + s[1].duration == 10 * 60)
    }

    @Test func unknownProjectFallsBackToDefault() {
        let s = build((0...4).map { sample(Double($0), proj: "deleted") } + (5...9).map { sample(Double($0), proj: nil) })
        #expect(s.count == 1)
        #expect(s[0].projectID == "a")
    }

    @Test func userSplit() {
        let at = base.addingTimeInterval(10 * 60)
        let s = build((0..<30).map { sample(Double($0)) }, splits: [at])
        #expect(s.count == 2)
        #expect(s[0].end == at)
        #expect(s[1].anchor == at)
        #expect(s[1].startsAtUserSplit)
        #expect(s[0].duration + s[1].duration == 30 * 60)
    }

    @Test func configurableThreshold() {
        let samples = (0...2).map { sample(Double($0)) } + (8...10).map { sample(Double($0)) }
        #expect(build(samples, threshold: 600).count == 1)
        #expect(build(samples, threshold: 300).count == 2)
    }
}

@Suite struct Overlays {
    private func sessions(_ entries: Entries) -> [WorkSession] {
        let samples = (0..<30).map { sample(Double($0), app: $0 < 20 ? "com.claude" : "com.chrome",
                                            name: $0 < 20 ? "Claude" : "Chrome", win: $0 < 20 ? "Quarterly report" : "Docs") }
        return SessionOverlay.apply(raw: build(samples, splits: entries.splits), entries: entries,
                                    defaultProjectID: "a", knownProjects: ["a", "b"])
    }

    @Test func automaticDefaults() {
        let s = sessions(Entries())
        #expect(s.count == 1)
        #expect(s[0].title == "Claude — Quarterly report")
        #expect(s[0].billable && !s[0].invoiced && !s[0].notWork && !s[0].edited)
        let usage = SessionOverlay.appBreakdown(s[0])
        #expect(usage.map(\.name) == ["Claude", "Chrome"])
        #expect(usage[0].seconds == 20 * 60)
        #expect(usage[1].seconds == 10 * 60)
    }

    @Test func editsApplyAndReset() {
        var entries = Entries()
        let anchor = sessions(entries)[0].anchor
        entries.update(anchor) { $0.title = "Kickoff"; $0.projectID = "b"; $0.invoiced = true; $0.billable = false }
        var s = sessions(entries)[0]
        #expect(s.title == "Kickoff" && s.projectID == "b" && s.invoiced && !s.billable && s.edited)
        entries.update(anchor) { $0 = SessionEdit() }  // reset to automatic
        #expect(entries.edits.isEmpty)
        s = sessions(entries)[0]
        #expect(s.title == "Claude — Quarterly report" && s.projectID == "a" && !s.edited)
    }

    @Test func deleteHidesFromTotalsAndCanBeRestored() {
        var entries = Entries()
        let anchor = sessions(entries)[0].anchor
        entries.update(anchor) { $0.deleted = true }
        #expect(sessions(entries)[0].deleted)
        #expect(!sessions(entries)[0].counted)
        entries.update(anchor) { $0.deleted = nil }
        #expect(entries.edits.isEmpty)
        #expect(sessions(entries)[0].counted)
    }

    @Test func adjustEndTrimsSamples() {
        var entries = Entries()
        let first = sessions(entries)[0]
        entries.update(first.anchor) { $0.end = first.start.addingTimeInterval(15 * 60) }
        let s = sessions(entries)[0]
        #expect(s.duration == 15 * 60)
        #expect(s.samples.count == 15)
        #expect(s.edited)
    }

    @Test func manualEntriesAreMerged() {
        var entries = Entries()
        entries.manual.append(ManualEntry(start: base.addingTimeInterval(-7200), end: base.addingTimeInterval(-3600),
                                          title: "Client call", projectID: "b"))
        let s = sessions(entries)
        #expect(s.count == 2)
        #expect(s[0].isManual && s[0].title == "Client call" && s[0].duration == 3600 && s[0].projectID == "b")
    }

    @Test func entriesRoundTrip() throws {
        var entries = Entries()
        entries.update(base) { $0.title = "x" }
        entries.splits = [base]
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        #expect(try dec.decode(Entries.self, from: enc.encode(entries)) == entries)
        #expect(try dec.decode(Entries.self, from: Data("{}".utf8)) == Entries())
        #expect(try dec.decode(WorklogSettings.self, from: Data("{}".utf8)) == WorklogSettings())
    }
}

@Suite struct Formats {
    @Test func timestampRoundTrip() {
        let line = "{\"t\":\"2026-11-10T14:35:00-05:00\",\"idle\":12,\"app\":\"com.anthropic.claudefordesktop\",\"appName\":\"Claude\",\"win\":\"Quarterly report\",\"url\":null,\"proj\":\"website\",\"shot\":\"1435.heic\"}"
        let s = Sample(jsonLine: Data(line.utf8))!
        #expect(s.t.timeIntervalSince1970 == 1_794_339_300)
        #expect(s.tz == -5 * 3600)
        #expect(s.day == "2026-11-10")
        #expect(s.jsonLine() == line)
        #expect(Timestamp.hhmm(s.t, tz: s.tz) == "1435")
        #expect(Timestamp.format(Date(timeIntervalSince1970: 951_782_400), tz: 19800) == "2000-02-29T05:30:00+05:30")
    }

    @Test func rounding() {
        #expect(ReportMath.round(100 * 60, toMinutes: 0) == 100 * 60)
        #expect(ReportMath.round(100 * 60, toMinutes: 6) == 102 * 60)
        #expect(ReportMath.round(100 * 60, toMinutes: 15) == 105 * 60)
        #expect(ReportMath.round(2 * 60, toMinutes: 15) == 15 * 60)
        #expect(ReportMath.hm(155 * 60) == "2:35")
    }
}
