import Foundation

/// Fast timestamp handling for the fixed log format `2026-11-10T14:35:00-05:00`.
public enum Timestamp {
    static func daysFromCivil(_ year: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    static func civilFromDays(_ days: Int) -> (y: Int, m: Int, d: Int) {
        let z = days + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (m <= 2 ? y + 1 : y, m, d)
    }

    private static func pad(_ v: Int, _ width: Int = 2) -> String {
        let s = String(v)
        return s.count >= width ? s : String(repeating: "0", count: width - s.count) + s
    }

    private static func localParts(_ date: Date, tz: Int) -> (y: Int, m: Int, d: Int, hh: Int, mm: Int, ss: Int) {
        let local = Int(date.timeIntervalSince1970.rounded(.down)) + tz
        let days = Int((Double(local) / 86400).rounded(.down))
        let secs = local - days * 86400
        let c = civilFromDays(days)
        return (c.y, c.m, c.d, secs / 3600, (secs % 3600) / 60, secs % 60)
    }

    /// `2026-11-10T14:35:00-05:00`
    public static func format(_ date: Date, tz: Int) -> String {
        let p = localParts(date, tz: tz)
        let sign = tz < 0 ? "-" : "+"
        let a = abs(tz)
        return "\(pad(p.y, 4))-\(pad(p.m))-\(pad(p.d))T\(pad(p.hh)):\(pad(p.mm)):\(pad(p.ss))\(sign)\(pad(a / 3600)):\(pad((a % 3600) / 60))"
    }

    /// `2026-11-10` — the local day (in the given UTC offset) a date falls on.
    public static func day(_ date: Date, tz: Int) -> String {
        let p = localParts(date, tz: tz)
        return "\(pad(p.y, 4))-\(pad(p.m))-\(pad(p.d))"
    }

    /// `1435` — HHmm in the given UTC offset.
    public static func hhmm(_ date: Date, tz: Int) -> String {
        let p = localParts(date, tz: tz)
        return pad(p.hh) + pad(p.mm)
    }

    public static func day(_ date: Date, in timeZone: TimeZone = .current) -> String {
        day(date, tz: timeZone.secondsFromGMT(for: date))
    }

    public static func parse(_ string: String) -> (date: Date, tz: Int)? {
        let u = Array(string.utf8)
        guard u.count >= 20 else { return nil }
        func num(_ from: Int, _ len: Int) -> Int? {
            guard from + len <= u.count else { return nil }
            var v = 0
            for i in from..<(from + len) {
                let c = u[i]
                guard c >= 48, c <= 57 else { return nil }
                v = v * 10 + Int(c - 48)
            }
            return v
        }
        guard u[4] == 45, u[7] == 45, u[10] == 84 || u[10] == 32, u[13] == 58, u[16] == 58,
              let y = num(0, 4), let mo = num(5, 2), let d = num(8, 2),
              let hh = num(11, 2), let mi = num(14, 2), let ss = num(17, 2),
              (1...12).contains(mo), (1...31).contains(d), hh < 24, mi < 60, ss < 61
        else { return nil }
        var i = 19
        if i < u.count, u[i] == 46 {  // skip fractional seconds
            i += 1
            while i < u.count, u[i] >= 48, u[i] <= 57 { i += 1 }
        }
        guard i < u.count else { return nil }
        var tz = 0
        if u[i] == 90 {
            guard i + 1 == u.count else { return nil }
        } else if u[i] == 43 || u[i] == 45 {
            guard i + 6 == u.count, u[i + 3] == 58, let oh = num(i + 1, 2), let om = num(i + 4, 2) else { return nil }
            tz = (oh * 3600 + om * 60) * (u[i] == 45 ? -1 : 1)
        } else {
            return nil
        }
        let epoch = daysFromCivil(y, mo, d) * 86400 + hh * 3600 + mi * 60 + ss - tz
        return (Date(timeIntervalSince1970: TimeInterval(epoch)), tz)
    }
}

/// One line of a raw daily log. Raw samples are never modified after being written.
public struct Sample: Equatable, Sendable {
    public var t: Date
    /// UTC offset (seconds) in effect when the sample was taken.
    public var tz: Int
    /// Seconds since the last keyboard/mouse input.
    public var idle: Int
    public var app: String?
    public var appName: String?
    public var win: String?
    public var url: String?
    public var proj: String?
    public var shot: String?

    public init(t: Date, tz: Int = 0, idle: Int, app: String? = nil, appName: String? = nil,
                win: String? = nil, url: String? = nil, proj: String? = nil, shot: String? = nil) {
        self.t = t; self.tz = tz; self.idle = idle; self.app = app; self.appName = appName
        self.win = win; self.url = url; self.proj = proj; self.shot = shot
    }

    /// Input happened during the last minute.
    public var isActive: Bool { idle < 60 }
    /// The moment of the last input before this sample.
    public var instant: Date { t.addingTimeInterval(-TimeInterval(max(0, idle))) }
    /// The log day this sample was written to.
    public var day: String { Timestamp.day(t, tz: tz) }
    public var displayApp: String { appName ?? app ?? "Unknown" }

    private static func quote(_ s: String?) -> String {
        guard let s else { return "null" }
        var out = "\""
        out.reserveCapacity(s.utf8.count + 2)
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x2028 || scalar.value == 0x2029 {
                    let hex = String(scalar.value, radix: 16)
                    out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    /// A single JSON line (no trailing newline) in the documented field order.
    public func jsonLine() -> String {
        "{\"t\":\"\(Timestamp.format(t, tz: tz))\",\"idle\":\(idle),\"app\":\(Self.quote(app)),\"appName\":\(Self.quote(appName)),\"win\":\(Self.quote(win)),\"url\":\(Self.quote(url)),\"proj\":\(Self.quote(proj)),\"shot\":\(Self.quote(shot))}"
    }

    /// Returns nil for anything that isn't a complete, valid sample line.
    public init?(jsonLine data: Data) {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let ts = obj["t"] as? String, let parsed = Timestamp.parse(ts),
              let idle = obj["idle"] as? NSNumber
        else { return nil }
        t = parsed.date
        tz = parsed.tz
        self.idle = max(0, idle.intValue)
        app = obj["app"] as? String
        appName = obj["appName"] as? String
        win = obj["win"] as? String
        url = obj["url"] as? String
        proj = obj["proj"] as? String
        shot = obj["shot"] as? String
    }
}

public enum LogReader {
    /// Parses a day log, skipping malformed lines (e.g. a line cut short by power loss).
    public static func parse(_ data: Data) -> [Sample] {
        var samples: [Sample] = []
        samples.reserveCapacity(data.count / 150 + 1)
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            if let sample = Sample(jsonLine: Data(line)) { samples.append(sample) }
        }
        return samples
    }

    public static func read(day: String) -> [Sample] {
        guard let data = try? Data(contentsOf: Paths.logFile(day: day)) else { return [] }
        return parse(data)
    }

    /// The newest sample of a day, read from the end of the file without loading all of it.
    public static func lastSample(day: String) -> Sample? {
        guard let handle = try? FileHandle(forReadingFrom: Paths.logFile(day: day)) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let tail: UInt64 = 16384
        guard (try? handle.seek(toOffset: size > tail ? size - tail : 0)) != nil,
              let data = try? handle.readToEnd() else { return nil }
        // A line cut in half at the start of the tail doesn't parse and is skipped.
        return parse(data).last
    }
}

public enum LogWriter {
    /// Appends one line with `O_APPEND` in a single `write()` call.
    @discardableResult
    public static func append(_ sample: Sample, to url: URL) -> Bool {
        let bytes = Array((sample.jsonLine() + "\n").utf8)
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == bytes.count
    }
}
