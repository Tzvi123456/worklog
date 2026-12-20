import AppKit
import WorklogCore

/// Tells the app the moments at which the user may have just come back, so "Which project?" can be
/// asked at once instead of at the recorder's next once-a-minute sample.
///
/// Nothing here polls. The signals are:
/// - the screen being unlocked or this user's session coming back (notifications the system sends
///   anyway). The Mac or its screens waking is passed on as a wake only: a Mac also wakes by
///   itself, so the app then waits for real input;
/// - the first key press, click or mouse movement after the user has been away. The listener is
///   only installed while the user is away, when there are no such events, and is removed at the
///   first one, so it never sees ordinary typing or mouse movement;
/// - one timer, set by the app for shortly before a break could be long enough to count (about
///   twice an hour with the default 30 minutes).
@MainActor
final class ReturnWatcher {
    /// Called on the main thread at each signal. `wake` is true when all that happened is that the
    /// Mac or its screens woke up.
    var onSignal: ((_ wake: Bool) -> Void)?

    private var observers: [NSObjectProtocol] = []
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var timer: Task<Void, Never>?
    private var lastUnlock: Date?

    nonisolated init() {}

    /// True for a few seconds after the screen was unlocked.
    var justUnlocked: Bool {
        guard let lastUnlock else { return false }
        return Date().timeIntervalSince(lastUnlock) < 5
    }

    /// True when this user's session is on the screen and not locked (the recorder's own test).
    /// Right after the unlock notice it is taken as unlocked, in case the system's record lags.
    func screenIsUnlocked() -> Bool {
        if justUnlocked { return true }
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["kCGSSessionOnConsoleKey"] as? Bool) == true && (session["CGSSessionScreenIsLocked"] as? Bool) != true
    }

    /// Seconds since the last keyboard or mouse input, measured the same way as the recorder does.
    static func idleSeconds() -> Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// Starts listening for wake and unlock. Call once.
    func start() {
        guard observers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.signal(wake: true)
                }
            })
        }
        observers.append(workspace.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.signal(wake: false)
            }
        })
        let unlocked = Notification.Name("com.apple.screenIsUnlocked")
        observers.append(DistributedNotificationCenter.default().addObserver(forName: unlocked, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.lastUnlock = Date()
                self.signal(wake: false)
            }
        })
    }

    /// Signals at the next key press, click, scroll or mouse movement, then stops listening.
    /// (Key presses in other apps are only reported to an app with Accessibility access; mouse and
    /// trackpad input always is.)
    func waitForInput() {
        guard globalMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.signal(wake: false)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.signal(wake: false)
            }
            return event
        }
    }

    /// Signals once, after this many seconds.
    func check(after seconds: TimeInterval) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            self.timer = nil
            self.signal(wake: false)
        }
    }

    /// Stops waiting for input and cancels the timer. Wake and unlock stay on.
    func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        timer?.cancel()
        timer = nil
    }

    private func signal(wake: Bool) {
        stop()
        onSignal?(wake)
    }
}
