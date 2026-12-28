import AppKit
import Charts
import SwiftUI
import UniformTypeIdentifiers
import WorklogCore

struct ReportsView: View {
    @Environment(AppModel.self) private var model

    @State private var preset: RangePreset = .thisWeek
    @State private var customFrom = Fmt.calendar.date(byAdding: .day, value: -30, to: Fmt.calendar.startOfDay(for: Date())) ?? Date()
    @State private var customTo = Fmt.calendar.startOfDay(for: Date())
    @State private var projectFilter: String?
    @State private var invoiceFilter: InvoiceFilter = .all
    @State private var recordingIncome = false
    @State private var report = Report(from: Date(), to: Date())
    @State private var exported: [WorkSession] = []
    @State private var askInvoiced = false
    @State private var exportingEverything = false
    /// The first day with anything recorded: where "All time" starts.
    @State private var firstDay: Date?

    private var interval: (from: Date, to: Date) {
        if let i = preset.interval() { return i }
        let cal = Fmt.calendar
        if preset == .allTime {
            let today = cal.startOfDay(for: Date())
            return (firstDay ?? today, cal.date(byAdding: .day, value: 1, to: today) ?? today)
        }
        let from = cal.startOfDay(for: min(customFrom, customTo))
        let to = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: max(customFrom, customTo))) ?? from
        return (from, to)
    }

    private var loadKey: String {
        "\(model.version)-\(interval.from.timeIntervalSince1970)-\(interval.to.timeIntervalSince1970)-\(projectFilter ?? "")-\(invoiceFilter.rawValue)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                controls
                overview
                section("Daily") { dailyChart }
                if report.projects.count > 1 {
                    section("Projects") { projectRows }
                }
                if !report.apps.isEmpty {
                    section("Most used") { appRows }
                }
                sessionsTable
                if !report.payments.isEmpty { incomeList }
            }
            .padding(.horizontal, 24).padding(.vertical, 24)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .task(id: loadKey) { await load() }
        .task { firstDay = await model.firstRecordedDay() }
        .sheet(isPresented: $recordingIncome) {
            IncomeSheet(projectID: model.multiProject ? projectFilter : nil).environment(model)
        }
        .sheet(isPresented: $exportingEverything) {
            ExportEverythingSheet(from: interval.from, to: interval.to, projectID: model.multiProject ? projectFilter : nil)
                .environment(model)
        }
        .alert("Mark as invoiced?", isPresented: $askInvoiced) {
            Button("Mark Invoiced") { model.setInvoiced(exported, true) }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("\(exported.count) billable session\(exported.count == 1 ? "" : "s") in this export.")
        }
    }

    private func load() async {
        let range = interval
        let filter = model.multiProject ? projectFilter : nil
        let sessions = await model.sessions(from: range.from, to: range.to)
        guard !Task.isCancelled else { return }
        report = Report.build(sessions: sessions, from: range.from, to: range.to, projectFilter: filter,
                              invoiceFilter: invoiceFilter, payments: model.entries.payments, settings: model.settings)
    }

    // MARK: Controls

    /// One row when the window is wide enough; otherwise the period on its own row and the filters
    /// and menus on a second, so nothing is cut off (custom dates need the most room).
    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                rangeControls
                Spacer(minLength: 16)
                actionControls
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) { rangeControls; Spacer(minLength: 0) }
                HStack(spacing: 10) { actionControls; Spacer(minLength: 0) }
            }
        }
    }

    private var rangeControls: some View {
        HStack(spacing: 10) {
            Picker("Range", selection: $preset) {
                ForEach(RangePreset.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().fixedSize()
            if preset == .custom {
                DatePicker("From", selection: $customFrom, displayedComponents: .date).labelsHidden().fixedSize()
                Text("to").foregroundStyle(.secondary).fixedSize()
                DatePicker("To", selection: $customTo, displayedComponents: .date).labelsHidden().fixedSize()
            } else {
                Text(report.periodTitle).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            }
        }
    }

    private var actionControls: some View {
        HStack(spacing: 10) {
            if model.multiProject { ProjectFilterPicker(selection: $projectFilter).fixedSize() }
            Picker("Invoiced", selection: $invoiceFilter) {
                ForEach(InvoiceFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().fixedSize()
            .help("Show and export only sessions that are, or are not, invoiced")
            Menu("Invoicing") {
                Button("Mark These \(notInvoiced.count) as Invoiced") { model.setInvoiced(notInvoiced, true) }
                    .disabled(notInvoiced.isEmpty)
                Button("Mark These \(invoiced.count) as Not Invoiced") { model.setInvoiced(invoiced, false) }
                    .disabled(invoiced.isEmpty)
                Divider()
                Button("Record Income…") { recordingIncome = true }
            }
            .fixedSize()
            Menu("Export") {
                Button("CSV…") { exportCSV() }.disabled(report.sessions.isEmpty)
                Button("PDF Summary…") { exportPDF() }.disabled(report.sessions.isEmpty)
                Divider()
                Button("Timesheet CSV (with customer notes)…") { exportTimesheet() }.disabled(report.sessions.isEmpty)
                Button("Export Everything…") { exportingEverything = true }
            }
            .fixedSize()
        }
    }

    private var notInvoiced: [WorkSession] { report.billableSessions.filter { !$0.invoiced } }
    private var invoiced: [WorkSession] { report.sessions.filter(\.invoiced) }

    // MARK: Overview

    /// The total leads; the money figures sit beside it at a smaller size.
    private var overview: some View {
        HStack(alignment: .lastTextBaseline, spacing: 32) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Total").font(.callout).foregroundStyle(.secondary)
                Text(Fmt.hm(report.total))
                    .font(.system(size: 44, weight: .semibold, design: .rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            }
            Spacer(minLength: 0)
            figure("Billable", Fmt.hm(report.billable))
            figure("Amount", Fmt.money(report.amount, currency: model.settings.currency))
            figure("Not invoiced", Fmt.money(report.uninvoicedAmount, currency: model.settings.currency))
            if report.received > 0 {
                figure("Received", Fmt.money(report.received, currency: model.settings.currency))
                figure("Owed", Fmt.money(report.owed, currency: model.settings.currency))
            }
        }
    }

    private func figure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.medium)).monospacedDigit().lineLimit(1)
        }
        .fixedSize()
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.weight(.semibold))
            content()
        }
    }

    // MARK: Daily chart

    private var dayCount: Int {
        max(1, Fmt.calendar.dateComponents([.day], from: report.from, to: report.to).day ?? 1)
    }

    /// Average over the days that have any time.
    private var dailyAverageHours: Double? {
        let days = Set(report.dayTotals.map(\.day)).count
        return days >= 2 ? report.total / 3600 / Double(days) : nil
    }

    private var dailyChart: some View {
        let projects = report.projects.map(\.project)
        return Chart {
            ForEach(report.dayTotals) { item in
                BarMark(x: .value("Day", item.day, unit: .day), y: .value("Hours", item.hours), width: .ratio(0.62))
                    .foregroundStyle(by: .value("Project", item.project.name))
                    .cornerRadius(3)
            }
            if let average = dailyAverageHours {
                RuleMark(y: .value("Average", average))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .foregroundStyle(Color.secondary.opacity(0.7))
                    .annotation(position: .top, alignment: .trailing, spacing: 2) {
                        Text("avg \(Fmt.hm(average * 3600))").font(.caption2).foregroundStyle(.secondary)
                    }
            }
        }
        .chartForegroundStyleScale(domain: projects.map(\.name), range: projects.map { Color(hex: $0.color) })
        .chartLegend(projects.count > 1 ? .visible : .hidden)
        .chartXScale(domain: report.from...max(report.from, report.to))
        .chartXAxis {
            if dayCount <= 7 {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisValueLabel(format: .dateTime.weekday(.abbreviated), centered: true)
                }
            } else {
                AxisMarks(values: .stride(by: .day, count: dayCount <= 31 ? 7 : 30)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                }
            }
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel { if let h = value.as(Double.self) { Text("\(Int(h))h") } }
            }
        }
        .frame(height: 190)
        .overlay {
            if report.dayTotals.isEmpty {
                Text("No time in this period").foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Lists

    private var projectRows: some View {
        let top = report.projects.map(\.seconds).max() ?? 1
        return VStack(spacing: 0) {
            ForEach(Array(report.projects.enumerated()), id: \.element.id) { index, summary in
                if index > 0 { Divider() }
                UsageRow(seconds: summary.seconds, top: top, color: Color(hex: summary.project.color),
                         trailing: Fmt.money(summary.amount, currency: model.settings.currency)) {
                    ProjectTag(project: summary.project, showName: false)
                    Text(summary.project.name).lineLimit(1)
                }
            }
        }
    }

    private var appRows: some View {
        let apps = Array(report.apps.prefix(8))
        let top = apps.first?.seconds ?? 1
        return VStack(spacing: 0) {
            ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                if index > 0 { Divider().padding(.leading, 34) }
                UsageRow(seconds: app.seconds, top: top, color: AppColor.forApp(app.id), trailing: nil) {
                    AppIconView(bundleID: app.id, name: app.name, size: 24)
                    Text(app.name).lineLimit(1)
                }
            }
        }
    }

    // MARK: Table

    /// A plain list sized to its rows (the system table pads short lists with empty striped rows).
    private var sessionsTable: some View {
        section("Sessions") {
            if report.sessions.isEmpty {
                Text("No sessions in this period").foregroundStyle(.secondary)
            } else {
                Card {
                    sessionLine(date: Text("Date"), title: Text("Description"), project: Text("Project"),
                                time: Text("Time"), duration: Text("Duration"), billable: Text("Billable"))
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                    LazyVStack(spacing: 0) {
                        ForEach(report.sessions.reversed()) { s in
                            Divider().padding(.leading, 16)
                            sessionLine(
                                date: Text(s.start.formatted(.dateTime.month(.abbreviated).day())).monospacedDigit(),
                                title: Text(s.title),
                                project: ProjectTag(project: model.project(s.projectID)),
                                time: Text(Fmt.range(s.start, s.end)).monospacedDigit().foregroundStyle(.secondary),
                                duration: Text(Fmt.hm(s.duration)).monospacedDigit().fontWeight(.medium),
                                billable: HStack(spacing: 6) {
                                    Image(systemName: "dollarsign")
                                        .foregroundStyle(s.billable ? Color.accentColor : Color.secondary.opacity(0.35))
                                    if s.invoiced { Badge(text: "Invoiced") }
                                })
                                .padding(.vertical, 8)
                        }
                    }
                }
            }
        }
    }

    // MARK: Income

    private var incomeList: some View {
        section("Income") {
            Card {
                ForEach(Array(report.payments.enumerated()), id: \.element.id) { index, payment in
                    if index > 0 { Divider().padding(.leading, 16) }
                    HStack(spacing: 12) {
                        Text(payment.date.formatted(.dateTime.month(.abbreviated).day())).monospacedDigit()
                            .frame(width: 62, alignment: .leading)
                        Text(payment.note.isEmpty ? "Income" : payment.note).lineLimit(1)
                        if let id = payment.projectID, model.multiProject { ProjectTag(project: model.project(id)) }
                        Spacer()
                        Text(Fmt.money(payment.amount, currency: model.settings.currency)).monospacedDigit().fontWeight(.medium)
                        Button { model.deletePayment(payment) } label: {
                            Image(systemName: "trash").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Delete this income record")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                }
            }
        }
    }

    private func sessionLine(date: some View, title: some View, project: some View, time: some View,
                             duration: some View, billable: some View) -> some View {
        HStack(spacing: 12) {
            date.frame(width: 62, alignment: .leading)
            title.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            project.lineLimit(1).frame(width: 130, alignment: .leading)
            time.lineLimit(1).frame(width: 140, alignment: .leading)
            duration.frame(width: 72, alignment: .trailing)
            billable.frame(width: 96, alignment: .leading).padding(.leading, 8)
        }
        .padding(.horizontal, 16)
    }

    // MARK: Export

    private var fileStem: String {
        let day = Date.FormatStyle().year().month(.twoDigits).day(.twoDigits)
        let last = Fmt.calendar.date(byAdding: .day, value: -1, to: report.to) ?? report.to
        let name = projectFilter.flatMap { model.project($0)?.name } ?? "Worklog"
        return "\(name) \(report.from.formatted(day)) to \(last.formatted(day))".replacingOccurrences(of: "/", with: "-")
    }

    private func savePanel(_ type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = fileStem + "." + (type.preferredFilenameExtension ?? "")
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func exportCSV() {
        guard let url = savePanel(.commaSeparatedText) else { return }
        do {
            try Data(Export.csv(report, settings: model.settings).utf8).write(to: url, options: .atomic)
            offerInvoiced()
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// One row per timesheet entry (project and day) with its customer note: the file to copy from.
    private func exportTimesheet() {
        let entries = Timesheet.entries(sessions: report.sessions, store: model.timesheet, settings: model.settings, calendar: Fmt.calendar)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = fileStem.replacingOccurrences(of: "Worklog", with: "Timesheet") + ".csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(SimpleCSV.timesheet(entries, settings: model.settings, calendar: Fmt.calendar).utf8).write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func exportPDF() {
        guard let url = savePanel(.pdf) else { return }
        if Export.pdf(report, settings: model.settings, to: url) { offerInvoiced() }
    }

    private func offerInvoiced() {
        exported = report.billableSessions.filter { !$0.invoiced }
        if !exported.isEmpty { askInvoiced = true }
    }
}

/// One line of a usage list: label, a bar proportional to the longest entry, and the time.
private struct UsageRow<Label: View>: View {
    let seconds: TimeInterval
    let top: TimeInterval
    let color: Color
    let trailing: String?
    @ViewBuilder var label: Label

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) { label }
                .frame(width: 190, alignment: .leading)
            GeometryReader { geo in
                Capsule()
                    .fill(color)
                    .frame(width: max(4, geo.size.width * seconds / max(1, top)), height: 6)
                    .frame(maxHeight: .infinity, alignment: .center)
            }
            Text(Fmt.hm(seconds)).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 76, alignment: .trailing)
            if let trailing {
                Text(trailing).monospacedDigit().frame(width: 96, alignment: .trailing)
            }
        }
        .frame(height: 36)
    }
}

/// "Record Income…" — money received, so Reports can show what is still owed.
private struct IncomeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let projectID: String?

    @State private var date = Date()
    @State private var amount: Double?
    @State private var note = ""
    @State private var project: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Amount", value: $amount, format: .number, prompt: Text("0"))
                DatePicker("Date", selection: $date, displayedComponents: .date)
                if model.multiProject {
                    Picker("Project", selection: $project) {
                        Text("Any project").tag(String?.none)
                        ForEach(model.activeProjects) { p in ProjectMenuLabel(project: p).tag(String?.some(p.id)) }
                    }
                }
                TextField("Note", text: $note, prompt: Text("Invoice 12"))
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Record Income") {
                    model.addPayment(Payment(date: date, amount: amount ?? 0, projectID: project,
                                             note: note.trimmingCharacters(in: .whitespacesAndNewlines)))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled((amount ?? 0) <= 0)
            }
            .padding(16)
        }
        .frame(width: 380)
        .onAppear { project = projectID }
    }
}
