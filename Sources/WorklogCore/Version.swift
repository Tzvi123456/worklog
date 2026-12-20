/// The one place Worklog's version, identifier and update feed are written. `build.sh` reads this
/// file to stamp and sign the app, and the agent helper reports the version.
public enum WorklogInfo {
    public static let version = "2.2.0"
    /// The app's bundle identifier. macOS ties permissions and preferences to it, so changing it
    /// after people have installed Worklog makes them grant permissions again.
    public static let bundleID = "local.worklog.app"
    /// The public GitHub repository that releases are downloaded from, as "owner/name". Empty = this
    /// build has no updates. `Set Up Updates.command` fills in this and the key below.
    public static let updatesRepo = "Tzvi123456/worklog"
    /// The public half of the key that releases are signed with. The app installs an update only
    /// if it was signed with the private half, which stays in the releaser's keychain.
    public static let updatesKey = "mdkDBvBqT98FO/g/kIuxAbHJtE0LrqUZBGX8HJhCXLs="
}
