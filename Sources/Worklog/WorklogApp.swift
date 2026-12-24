import AppKit
import SwiftUI
import WorklogCore

@main
enum Main {
    static func main() {
        // `Worklog --unregister` (used by uninstall.sh) stops Worklog opening at login, without
        // showing any window.
        if CommandLine.arguments.contains("--unregister") {
            try? LoginItem.set(false)
            exit(0)
        }
        // `Worklog --version` prints the version and exits. build.sh runs it to prove that a
        // freshly built app starts at all (everything it links to is in place) before installing it.
        if CommandLine.arguments.contains("--version") {
            print("Worklog \(WorklogInfo.version)")
            exit(0)
        }
        WorklogApp.main()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static let openMainWindow = Notification.Name("WorklogOpenMainWindow")

    /// Opened by macOS at login: stay in the menu bar instead of putting a window in front of the user.
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard LoginItem.openedAtLogin else { return }
        DispatchQueue.main.async {
            for window in NSApp.windows where window.title == "Worklog" { window.close() }
        }
    }

    /// Clicking the Dock icon must bring the window back. The menu bar item counts as a visible
    /// window, so AppKit wouldn't do it on its own.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !sender.windows.contains(where: { $0.title == "Worklog" && $0.isVisible && !$0.isMiniaturized }) {
            NotificationCenter.default.post(name: Self.openMainWindow, object: nil)
        }
        return true
    }
}

struct WorklogApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Worklog", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 860, minHeight: 540)
        }
        .defaultSize(width: 1080, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {}
            // ⌘Q asks first: quitting stops recording, and a quit by mistake used to go unnoticed.
            // Logging out, restarting, updates and installs still quit straight away (they don't
            // come through this command).
            CommandGroup(replacing: .appTermination) {
                Button("Quit Worklog") { QuitConfirmation.ask(model) }
                    .keyboardShortcut("q")
            }
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Updates.check() }
                    .disabled(!Updates.available)
            }
        }

        MenuBarExtra {
            MenuBarView()
                .environment(model)
        } label: {
            // The clock, plus the current project's mark when it says something: there is more
            // than one project, Worklog is waiting to hear which it is (a grey "?"), or the user is
            // not working (a grey dash).
            MenuBarLabel(dimmed: model.isPaused || model.notWorking,
                         mark: model.multiProject || model.awaitingJob || model.notWorking
                             ? ProjectMark.image(for: model.currentProject, side: 16) : nil)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct SidebarRow: View {
    let section: SidebarSection
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: section.symbol)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 22)
                Text(section.rawValue).fontWeight(isSelected ? .semibold : .regular)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(isSelected ? Color.primary.opacity(0.09) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Always alive while the app runs, so it can reopen the main window on request.
private struct MenuBarLabel: View {
    @Environment(\.openWindow) private var openWindow
    let dimmed: Bool
    var mark: NSImage?

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: MenuBarIcon.image(dimmed: dimmed))
            if let mark { Image(nsImage: mark) }
        }
        .onReceive(NotificationCenter.default.publisher(for: AppDelegate.openMainWindow)) { _ in
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

enum MenuBarIcon {
    /// Clock template image; a low alpha renders it dimmed in the menu bar.
    static func image(dimmed: Bool) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        let base = NSImage(systemSymbolName: "clock", accessibilityDescription: "Worklog")?
            .withSymbolConfiguration(config) ?? NSImage()
        guard dimmed else { base.isTemplate = true; return base }
        let image = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.4)
            return true
        }
        image.isTemplate = true
        return image
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            // Custom rows rather than List(selection:): the selected row gets a quiet grey
            // highlight (like Mail) instead of the system's solid accent fill.
            List {
                ForEach(Array(SidebarSection.allCases.enumerated()), id: \.element) { index, section in
                    SidebarRow(section: section, isSelected: model.section == section) { model.section = section }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                        .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
        } detail: {
            Group {
                switch model.section {
                case .timeline: TimelineView()
                case .notes: NotesView()
                case .reports: ReportsView()
                case .settings: SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .navigationTitle("Worklog")
        .modifier(MinuteRefresh())
        .sheet(isPresented: $model.showOnboarding) {
            OnboardingView().environment(model)
        }
    }
}

/// Quitting stops recording until Worklog is opened again (macOS reopens it only at login), so the
/// user's own Quit asks first and offers to pause instead.
@MainActor
enum QuitConfirmation {
    static func ask(_ model: AppModel) {
        let alert = NSAlert()
        alert.messageText = "Quit Worklog?"
        alert.informativeText = LoginItem.isOn
            ? "Worklog records only while it is open. After you quit, no time is recorded until you open it again or log in to this Mac again.\n\nTo stop recording for a while, pause instead."
            : "Worklog records only while it is open. After you quit, no time is recorded until you open it again.\n\nTo stop recording for a while, pause instead."
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: model.isPaused ? "Quit" : "Pause Instead")
        if !model.isPaused { alert.addButton(withTitle: "Quit") }
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertSecondButtonReturn:
            if model.isPaused { NSApp.terminate(nil) } else { model.pause(minutes: nil) }
        case .alertThirdButtonReturn:
            NSApp.terminate(nil)
        default:
            break
        }
    }
}
