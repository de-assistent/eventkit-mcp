import Foundation

/// Where an installed app may read its config. The installed app holds the Calendar and
/// Reminders grant, so it serves only the config in the support folder (and the token beside it),
/// not one that any other program could hand it with `--config`.
public enum ConfigLocation {
    /// True when `config` is directly in `supportDir`, after symbolic links in both are resolved.
    public static func allowed(_ config: URL, supportDir: URL) -> Bool {
        let folder = config.standardizedFileURL.deletingLastPathComponent().resolvingSymlinksInPath()
        return folder.path == supportDir.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// The identifier in the app's Info.plist (support/Info.plist), which the signature covers.
    public static let bundleIdentifier = "nl.de-assistent.eventkit-mcp"

    /// True when the binary runs from an app bundle (an installed "EventKit MCP.app", in /Library
    /// or in the user's support folder), not from a build folder. Also by identifier, so a copy of
    /// the app in a folder renamed to drop ".app" (which keeps the signature) still counts.
    public static func isInstalled(_ bundle: Bundle = .main) -> Bool {
        bundle.bundleURL.pathExtension == "app" || bundle.bundleIdentifier == bundleIdentifier
    }
}
