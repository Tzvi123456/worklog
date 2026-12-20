import Foundation
import Sparkle

/// Checking for and installing new versions, done by Sparkle (the updater most Mac apps outside
/// the App Store use). It reads the list of releases from the address in Info.plist (SUFeedURL),
/// and installs a download only if it carries a valid signature for the key in Info.plist
/// (SUPublicEDKey). `build.sh` writes both from Version.swift; a build made without them has no
/// updates and says so.
///
/// Sparkle asks the user once whether to check automatically. Nothing is fetched before that.
@MainActor
enum Updates {
    private static let controller: SPUStandardUpdaterController? = {
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        guard !feed.isEmpty, !key.isEmpty else { return nil }
        return SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }()

    /// False when this build was made without an update feed.
    static var available: Bool { controller != nil }

    /// Starts the updater, so that the checks the user agreed to happen. Call once at launch.
    static func start() { _ = controller }

    /// Checks now and shows the result: the new version with an Install button, or "up to date".
    static func check() { controller?.checkForUpdates(nil) }

    /// Whether Worklog checks by itself from time to time.
    static var checksAutomatically: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }
}
