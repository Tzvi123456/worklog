import AppKit
import ApplicationServices
import ServiceManagement

/// The macOS privacy permissions Worklog can use. All are optional: without any of them Worklog
/// still records when the user was active and in which app.
enum Permissions {
    struct Status: Equatable, Sendable {
        var accessibility = false
        var screenRecording = false
        /// nil = not known yet: neither Safari nor Chrome is running, or the user hasn't been asked.
        var automation: Bool?
    }

    enum Kind: Sendable {
        case accessibility, screenRecording, automation
    }

    /// What can be read at once, without asking another app (so it is safe on the main thread).
    static func quickStatus() -> Status {
        Status(accessibility: AXIsProcessTrusted(), screenRecording: CGPreflightScreenCaptureAccess())
    }

    /// The full status. Never shows a prompt. It asks the running browsers, so call it off the main thread.
    static func status() -> Status {
        var status = quickStatus()
        status.automation = automation(prompt: false)
        return status
    }

    /// Shows the system's own request for one permission. The Automation request waits for the
    /// user's answer, so call that one off the main thread.
    static func request(_ kind: Kind) {
        switch kind {
        case .accessibility: _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .screenRecording: _ = CGRequestScreenCaptureAccess()
        case .automation: _ = automation(prompt: true)
        }
    }

    /// Whether Worklog may ask Safari and Chrome for their front tab (those of them that are running).
    private static func automation(prompt: Bool) -> Bool? {
        var result: Bool?
        for bundleID in ["com.apple.Safari", "com.google.Chrome"]
        where !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
            let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
            let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, prompt)
            if status == noErr { result = true } else if result == nil, status == OSStatus(errAEEventNotPermitted) { result = false }
        }
        return result
    }

    enum Pane: String {
        case accessibility = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case screenRecording = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case automation = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        case loginItems = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
    }

    static func open(_ pane: Pane) {
        if let url = URL(string: pane.rawValue) { NSWorkspace.shared.open(url) }
    }
}

/// Opening Worklog when the user logs in. Worklog records only while it is open, so this is what
/// keeps recording going across restarts.
enum LoginItem {
    static var status: SMAppService.Status { SMAppService.mainApp.status }
    static var isOn: Bool { status == .enabled }
    /// macOS is waiting for the user to allow it in System Settings → Login Items.
    static var needsApproval: Bool { status == .requiresApproval }

    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }

    /// True when macOS opened Worklog as a login item (as opposed to the user opening it).
    static var openedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == AEEventID(kAEOpenApplication)
            && event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }
}
