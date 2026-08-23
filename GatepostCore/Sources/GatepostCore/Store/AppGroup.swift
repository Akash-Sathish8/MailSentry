import Foundation

/// The app group is the only channel between the extension and the companion
/// app — this is the single place its identifier and layout live.
public enum AppGroup {
    public static let identifier = "group.com.akashsathish.mailsentry"

    public static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    public static var findingsDirectory: URL? {
        containerURL?.appendingPathComponent("Findings", isDirectory: true)
    }

    public static var logsDirectory: URL? {
        containerURL?.appendingPathComponent("Logs", isDirectory: true)
    }
}
