import Foundation
import GatepostCore
import GatewayCore
import ServiceManagement

/// Pre-release builds had a Safe Mailbox: two launchd agents, a local IMAP
/// credential, and sanitized mail copies in the app group. Updating over one
/// of those builds must not leave mail copies or background items behind.
/// Gated on leftovers existing, so a normal launch does nothing.
enum RetiredMirrorCleanup {
    private static let agentPlists = [
        "com.akashsathish.mailsentry.mirror.plist",
        "com.akashsathish.mailsentry.imapd.plist",
    ]

    /// Exactly the names the retired feature wrote directly in Gateway/; the
    /// gateway's own files share that directory.
    private static let leftovers = [
        "messages", "index.json", "store.lock", "uidvalidity.last",
        "mirror-state.json", "mirror-last-launch.json", "mirror.lock",
        "mirror-activity.log", "mirror-activity.log.1",
        "imapd-state.json", "imapd.lock",
    ]

    static func run() {
        guard let directory = AppGroup.gatewayDirectory else { return }
        let found = leftovers
            .map { directory.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !found.isEmpty else { return }

        // Best effort: the plists are gone from this bundle, so the system may
        // already consider these unregistered.
        for plist in agentPlists {
            try? SMAppService.agent(plistName: plist).unregister()
        }
        CredentialStore.deleteRetiredLocalIMAP()
        for url in found {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
