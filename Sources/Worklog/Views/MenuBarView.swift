import AppKit
import SwiftUI
import WorklogCore

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TrackingStatusLabel()
                Spacer()
                PauseControl(large: false)
            }
            HStack {
                Text("Project").foregroundStyle(.secondary)
                Spacer()
                CurrentProjectSwitcher()
            }
            if model.awaitingJob {
                Button("Choose Project…") { JobPromptController.shared.show(.whichJob, model: model) }
                    .controlSize(.small)
            }
            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Today").font(.callout).foregroundStyle(.secondary)
                    Text(Fmt.hm(model.todayTotal))
                        .font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("This week").font(.callout).foregroundStyle(.secondary)
                    Text(Fmt.hm(model.weekTotal)).font(.title3.weight(.medium)).monospacedDigit()
                }
            }
            .padding(.vertical, 2)
            Divider()
            HStack {
                Button("Open Worklog") {
                    NSApp.keyWindow?.close()
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("Quit Worklog") { QuitConfirmation.ask(model) }
                    .help("Stops recording until you open Worklog again")
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 270)
        // Totals refresh at most once a minute, and only while this panel is open.
        .modifier(MinuteRefresh())
    }
}
