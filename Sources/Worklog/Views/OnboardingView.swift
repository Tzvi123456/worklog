import AppKit
import SwiftUI
import WorklogCore

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var step = 0
    @State private var openAtLogin = true

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            Group {
                switch step {
                case 0:
                    page(title: "Automatic time tracking") {
                        Text("Worklog records when you're active on this Mac and groups that time into sessions you can bill from.")
                        Text("Everything stays on this Mac.").foregroundStyle(.secondary)
                    }
                case 1:
                    page(title: "Keep Worklog open") {
                        Text("Worklog records while it is open. It lives in the menu bar, so you can close this window. Quitting Worklog stops recording.")
                        Toggle("Open Worklog when I log in", isOn: $openAtLogin)
                        if let error = model.lastError {
                            Text(error).font(.caption).foregroundStyle(.orange)
                        }
                    }
                default:
                    page(title: "Optional details") {
                        extra(title: "Window titles", detail: "Names each session by what was open. Needs Accessibility.",
                              granted: model.permissions.accessibility, isOn: $model.settings.captureWindowTitles,
                              kind: .accessibility, pane: .accessibility)
                        extra(title: "Screenshots", detail: "One every few minutes, stored on this Mac. Needs Screen Recording.",
                              granted: model.permissions.screenRecording, isOn: $model.settings.screenshotsEnabled,
                              kind: .screenRecording, pane: .screenRecording)
                        Text("You can change these at any time in Settings.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            Divider()
            HStack {
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { i in
                        Circle().fill(i == step ? Color.accentColor : Color.secondary.opacity(0.3)).frame(width: 7, height: 7)
                    }
                }
                Spacer()
                if step > 0 { Button("Back") { step -= 1 } }
                if step < 2 {
                    Button("Continue") {
                        if step == 1 { model.setOpensAtLogin(openAtLogin) }
                        step += 1
                    }
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Done") { finish() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .frame(width: 460, height: 290)
        .interactiveDismissDisabled()
        // Coming back from System Settings: read the permissions again.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshStatus()
        }
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: AppModel.loginItemOfferedKey)
        model.settings.onboardingDone = true
        model.showOnboarding = false
    }

    private func page<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.weight(.semibold)).padding(.bottom, 2)
            content()
        }
        .padding(.horizontal, 28)
        .padding(.top, 30)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func extra(title: String, detail: String, granted: Bool, isOn: Binding<Bool>,
                       kind: Permissions.Kind, pane: Permissions.Pane) -> some View {
        HStack(alignment: .top) {
            Toggle(isOn: isOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.medium)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if granted {
                Label("Granted", systemImage: "checkmark.circle.fill").foregroundStyle(.green).labelStyle(.iconOnly)
            } else {
                Button("Grant") {
                    isOn.wrappedValue = true
                    model.requestPermission(kind)
                    Permissions.open(pane)
                }
            }
        }
    }
}
