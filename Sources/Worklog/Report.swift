import AppKit
import Foundation
import WorklogCore

enum RangePreset: String, CaseIterable, Identifiable {
    case thisWeek = "This week", lastWeek = "Last week", thisMonth = "This month", lastMonth = "Last month"
    case allTime = "All time", custom = "Custom"
    var id: String { rawValue }

    /// `[start, end)` for the preset; nil for custom and for all time (the view knows where those start).
    func interval(now: Date = Date()) -> (from: Date, to: Date)? {
        let cal = Fmt.calendar
        switch self {
        case .thisWeek, .lastWeek:
            var start = Fmt.weekStart(for: now)
            if self == .lastWeek { start = cal.date(byAdding: .day, value: -7, to: start) ?? start }
            return (start, cal.date(byAdding: .day, value: 7, to: start) ?? start)
        case .thisMonth, .lastMonth:
            var start = cal.dateInterval(of: .month, for: now)?.start ?? now
            if self == .lastMonth { start = cal.date(byAdding: .month, value: -1, to: start) ?? start }
            return (start, cal.date(byAdding: .month, value: 1, to: start) ?? start)
        case .allTime, .custom:
            return nil
        }
    }
}

enum InvoiceFilter: String, CaseIterable, Identifiable {
    case all = "All sessions", notInvoiced = "Not invoiced", invoiced = "Invoiced"
    var id: String { rawValue }
}

struct DayProjectTotal: Identifiable {
    let day: Date
    let project: Project
    /// All counted time (rounded per the rounding setting).
    var seconds: TimeInterval
    /// Billable part.
    var billable: TimeInterval
    /// Billable and not yet invoiced.
    var uninvoiced: TimeInterval
    var id: String { "\(day.timeIntervalSince1970)-\(project.id)" }
    var hours: Double { seconds / 3600 }
}

struct ProjectSummary: Identifiable {
    let project: Project
    let rate: Double
    var days: [DayProjectTotal]
    var id: String { project.id }
    var seconds: TimeInterval { days.reduce(0) { $0 + $1.seconds } }
    var billable: TimeInterval { days.reduce(0) { $0 + $1.billable } }
    var uninvoiced: TimeInterval { days.reduce(0) { $0 + $1.uninvoiced } }
    var amount: Double { billable / 3600 * rate }
    var uninvoicedAmount: Double { uninvoiced / 3600 * rate }
}

/// Everything the Reports view and the exports show, computed once per load.
struct Report {
    var from: Date
    var to: Date
    /// Counted sessions in range (after the project filter), oldest first.
    var sessions: [WorkSession] = []
    var projects: [ProjectSummary] = []
    var apps: [AppUsage] = []
    /// Income recorded in the period (for the filtered project, plus income not tied to a project).
    var payments: [Payment] = []

    var received: Double { payments.reduce(0) { $0 + $1.amount } }
    /// What the period's billable work comes to, minus what has been recorded as received.
    var owed: Double { max(0, amount - received) }

    var total: TimeInterval { projects.reduce(0) { $0 + $1.seconds } }
    var billable: TimeInterval { projects.reduce(0) { $0 + $1.billable } }
    var amount: Double { projects.reduce(0) { $0 + $1.amount } }
    var uninvoicedAmount: Double { projects.reduce(0) { $0 + $1.uninvoicedAmount } }
    var dayTotals: [DayProjectTotal] { projects.flatMap(\.days).sorted { $0.day < $1.day } }
    var billableSessions: [WorkSession] { sessions.filter(\.billable) }

    static func build(sessions all: [WorkSession], from: Date, to: Date, projectFilter: String?,
                      invoiceFilter: InvoiceFilter = .all, payments: [Payment] = [],
                      settings: WorklogSettings) -> Report {
        var report = Report(from: from, to: to)
        let cal = Fmt.calendar
        report.sessions = all.filter { s in
            guard s.counted, projectFilter == nil || s.projectID == projectFilter else { return false }
            switch invoiceFilter {
            case .all: return true
            case .notInvoiced: return !s.invoiced
            case .invoiced: return s.invoiced
            }
        }
        report.payments = payments
            .filter { $0.date >= from && $0.date < to && (projectFilter == nil || $0.projectID == nil || $0.projectID == projectFilter) }
            .sorted { $0.date > $1.date }
        let rounding = settings.roundingMinutes

        // Rounding is applied to each day's total per project (not to individual sessions).
        var byProject: [String: [Date: [WorkSession]]] = [:]
        for s in report.sessions { byProject[s.projectID, default: [:]][cal.startOfDay(for: s.start), default: []].append(s) }
        for project in settings.projects {
            guard let days = byProject[project.id] else { continue }
            let totals = days.map { day, list in
                func sum(_ filter: (WorkSession) -> Bool) -> TimeInterval {
                    ReportMath.round(list.filter(filter).reduce(0) { $0 + $1.duration }, toMinutes: rounding)
                }
                return DayProjectTotal(day: day, project: project, seconds: sum { _ in true },
                                       billable: sum(\.billable), uninvoiced: sum { $0.billable && !$0.invoiced })
            }
            report.projects.append(ProjectSummary(project: project, rate: settings.rate(for: project.id),
                                                  days: totals.sorted { $0.day < $1.day }))
        }

        var apps: [String: AppUsage] = [:]
        for s in report.sessions {
            for usage in SessionOverlay.appBreakdown(s) {
                apps[usage.id] = AppUsage(id: usage.id, name: usage.name, seconds: (apps[usage.id]?.seconds ?? 0) + usage.seconds)
            }
        }
        report.apps = apps.values.sorted { $0.seconds > $1.seconds }
        return report
    }

    var periodTitle: String {
        let last = Fmt.calendar.date(byAdding: .day, value: -1, to: to) ?? to
        return Fmt.dayRange(from, last)
    }
}

enum Export {
    private static func field(_ s: String) -> String {
        s.contains(where: { ",\"\n\r".contains($0) }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }

    /// One row per session, grouped by project.
    static func csv(_ report: Report, settings: WorklogSettings) -> String {
        let day = Date.FormatStyle().year().month(.twoDigits).day(.twoDigits)
        var rows = ["Project,Client,Date,Start,End,Description,Duration,Hours,Billable,Invoiced"]
        for summary in report.projects {
            for s in report.sessions where s.projectID == summary.project.id {
                rows.append([
                    summary.project.name, summary.project.client, s.start.formatted(day),
                    Fmt.time(s.start), Fmt.time(s.end), s.title, ReportMath.hm(s.duration),
                    String(format: "%.2f", s.duration / 3600), s.billable ? "Yes" : "No", s.invoiced ? "Yes" : "No",
                ].map(field).joined(separator: ","))
            }
        }
        return rows.joined(separator: "\n") + "\n"
    }

    /// A clean, printable summary of billable time to attach to an invoice.
    static func pdf(_ report: Report, settings: WorklogSettings, to url: URL) -> Bool {
        let paper = NSPrintInfo.shared.paperSize
        var box = CGRect(x: 0, y: 0, width: paper.width > 0 ? paper.width : 612, height: paper.height > 0 ? paper.height : 792)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return false }
        let margin: CGFloat = 56
        let left = margin, right = box.width - margin
        var y = box.height - margin

        let previous = NSGraphicsContext.current
        defer { NSGraphicsContext.current = previous }

        func beginPage() {
            ctx.beginPDFPage(nil)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            y = box.height - margin
        }
        func need(_ height: CGFloat) {
            if y - height < margin { ctx.endPDFPage(); beginPage() }
        }
        func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular, mono: Bool = false) -> NSFont {
            mono ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        }
        func line(_ leftText: String, _ rightText: String = "", size: CGFloat = 10.5, weight: NSFont.Weight = .regular,
                  color: NSColor = .black, gap: CGFloat = 6) {
            let height = size * 1.25
            need(height + gap)
            y -= height
            let attrs: [NSAttributedString.Key: Any] = [.font: font(size, weight), .foregroundColor: color]
            (leftText as NSString).draw(at: CGPoint(x: left, y: y), withAttributes: attrs)
            if !rightText.isEmpty {
                let rAttrs: [NSAttributedString.Key: Any] = [.font: font(size, weight, mono: true), .foregroundColor: color]
                let width = (rightText as NSString).size(withAttributes: rAttrs).width
                (rightText as NSString).draw(at: CGPoint(x: right - width, y: y), withAttributes: rAttrs)
            }
            y -= gap
        }
        func rule(_ alpha: CGFloat = 0.2) {
            need(8)
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(0.5)
            ctx.move(to: CGPoint(x: left, y: y)); ctx.addLine(to: CGPoint(x: right, y: y)); ctx.strokePath()
            y -= 4
        }

        let gray = NSColor(white: 0.4, alpha: 1)
        let currency = settings.currency
        let billed = report.projects.filter { $0.billable > 0 }
        let clients = Array(Set(billed.map(\.project.client).filter { !$0.isEmpty })).sorted()

        beginPage()
        line("Time Summary", size: 22, weight: .semibold, gap: 10)
        if !settings.userName.isEmpty { line(settings.userName, size: 12, weight: .medium, gap: 3) }
        if !clients.isEmpty { line("Client: " + clients.joined(separator: ", "), color: gray, gap: 3) }
        line("Period: " + report.periodTitle, color: gray, gap: 3)
        if settings.roundingMinutes > 0 { line("Daily totals rounded to \(settings.roundingMinutes) minutes", color: gray, gap: 3) }
        y -= 14

        for summary in billed {
            need(90)
            let heading = summary.project.client.isEmpty || summary.project.client == summary.project.name
                ? summary.project.name : "\(summary.project.name) (\(summary.project.client))"
            line(heading, size: 13, weight: .semibold, gap: 6)
            rule(0.35)
            line("Date", "Hours", size: 9, weight: .medium, color: gray, gap: 4)
            for day in summary.days where day.billable > 0 {
                line(day.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year()), ReportMath.hm(day.billable), gap: 5)
            }
            rule()
            line("Total", ReportMath.hm(summary.billable) + String(format: "  (%.2f h)", summary.billable / 3600), weight: .semibold, gap: 4)
            line("Rate", Fmt.money(summary.rate, currency: currency) + " / h", color: gray, gap: 4)
            line("Amount", Fmt.money(summary.amount, currency: currency), weight: .semibold, gap: 4)
            y -= 18
        }

        if billed.isEmpty {
            line("No billable time in this period.", color: gray)
        } else {
            need(60)
            rule(0.6)
            line("Grand total", ReportMath.hm(report.billable) + String(format: "  (%.2f h)", report.billable / 3600), size: 12, weight: .semibold, gap: 5)
            line("Amount due", Fmt.money(report.amount, currency: currency), size: 14, weight: .bold, gap: 5)
        }

        ctx.endPDFPage()
        ctx.closePDF()
        return true
    }
}
