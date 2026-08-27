import Foundation

/// The app group is the only channel between the extension and the companion
/// app — this is the single place its identifier and layout live.
public enum AppGroup {
    /// Team-ID-prefixed on purpose: that is the macOS-native app group format
    /// with automatic, prompt-free access. The iOS-style "group.*" form is
    /// TCC-protected on macOS 15+ and produced a container-access prompt per
    /// helper launch (one per mirror cycle) on development builds — found
    /// live 2026-08-26.
    public static let identifier = "6LUH3937N2.com.akashsathish.mailsentry"

    public static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    public static var findingsDirectory: URL? {
        containerURL?.appendingPathComponent("Findings", isDirectory: true)
    }

    public static var logsDirectory: URL? {
        containerURL?.appendingPathComponent("Logs", isDirectory: true)
    }

    /// Gateway activity log and related state (v2).
    public static var gatewayDirectory: URL? {
        containerURL?.appendingPathComponent("Gateway", isDirectory: true)
    }

    /// Pending agent actions awaiting user approval (v2).
    public static var actionsDirectory: URL? {
        containerURL?.appendingPathComponent("Actions", isDirectory: true)
    }
}
