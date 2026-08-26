import AppKit
import Foundation
import Observation
import ServiceManagement
import GatepostCore
import GatewayCore

/// State for the Safe Mailbox settings tab: the agent-visibility config, the
/// launchd agent's registration (which IS the enable switch — one source of
/// truth, no shadow flag), and the mirror's on-disk cycle state.
@Observable
final class MirrorModel {
    static let agentPlistName = "com.akashsathish.mailsentry.mirror.plist"
    static let imapdPlistName = "com.akashsathish.mailsentry.imapd.plist"

    // Agent-visibility config.
    var mainAddress = ""
    var aliases: [String] = []
    var newAlias = ""

    private(set) var sourceAddress: String?
    private(set) var registration: SMAppService.Status = .notRegistered
    private(set) var imapdRegistration: SMAppService.Status = .notRegistered
    private(set) var state: MirrorState?
    private(set) var serverState: LocalServerState?
    private(set) var localCredentials: LocalIMAPCredentials?
    private(set) var localPort: UInt16 = Settings.mirrorLocalPortDefault
    private(set) var serverDead = false
    private(set) var cycleStale = false
    var statusMessage: String?
    var toggleError: String?
    var checking = false

    private let settings = Settings()
    private var enabledAt: Date?

    /// The gateway (source) account address; nil when the gateway slot is
    /// gone — a state the tab must surface instead of pretending all is well.
    var sourceMissing: Bool { sourceAddress == nil }

    /// The safe mailbox lives on this Mac — the gateway account is the only
    /// setup the mirror needs.
    var canEnable: Bool { !sourceMissing }

    var enabled: Bool {
        registration == .enabled || registration == .requiresApproval
    }

    var requiresApproval: Bool {
        registration == .requiresApproval || imapdRegistration == .requiresApproval
    }

    func refresh() {
        sourceAddress = CredentialStore.load()?.account.emailAddress
        mainAddress = settings.mirrorMainAddress ?? ""
        aliases = settings.mirrorAliases
        registration = SMAppService.agent(plistName: Self.agentPlistName).status
        imapdRegistration = SMAppService.agent(plistName: Self.imapdPlistName).status
        state = MirrorStateStore.appGroup()?.load()
        serverState = LocalServerStateStore.appGroup()?.load()
        localCredentials = CredentialStore.loadLocalIMAP()
        localPort = settings.mirrorLocalPort
        refreshLiveness()
    }

    /// The state files alone can lie: a crashed process leaves its pid and
    /// timestamps behind, and a launchd agent that never spawns writes
    /// nothing at all. Probe the pid and the cycle recency directly.
    private func refreshLiveness() {
        serverDead = false
        if imapdRegistration == .enabled, let pid = serverState?.pid {
            // Fresh startedAt = the instance may still be coming up after an
            // enable or KeepAlive restart; don't flash a false warning.
            let fresh = serverState?.startedAt.map { Date().timeIntervalSince($0) < 30 } ?? false
            if !fresh, kill(pid_t(pid), 0) == -1, errno == ESRCH {
                serverDead = true
            }
        }
        var lastSign = state?.lastCycleAt
        if let dir = AppGroup.gatewayDirectory,
           let data = try? Data(contentsOf: dir.appendingPathComponent("mirror-last-launch.json")),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String],
           let at = dict["at"].flatMap({ ISO8601DateFormatter().date(from: $0) }) {
            lastSign = max(lastSign ?? .distantPast, at)
        }
        cycleStale = false
        if registration == .enabled, displayedMirrorError == nil {
            let grace = enabledAt.map { Date().timeIntervalSince($0) < 180 } ?? false
            if !grace, Date().timeIntervalSince(lastSign ?? .distantPast) > 180 {
                cycleStale = true
            }
        }
    }

    /// The helper flags credentials it cannot read; when the app cannot read
    /// them either this is plain not-set-up, which has its own prompt — not a
    /// fault worth a red banner.
    var displayedMirrorError: String? {
        guard let error = state?.lastError else { return nil }
        if sourceMissing, error.contains("credentials unreadable") { return nil }
        return error
    }

    func copyToPasteboard(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    /// New random password to the keychain; the running imapd re-reads per
    /// LOGIN, so it applies to the next connection without a restart.
    func regenerateLocalPassword() {
        let credentials = LocalIMAPCredentials.generate()
        do {
            try CredentialStore.saveLocalIMAP(credentials)
            localCredentials = credentials
            statusMessage = "New password saved. Agents using the old one are refused at their next login."
        } catch {
            statusMessage = "Keychain save failed: \(error)"
        }
    }

    func testLocal() {
        checking = true
        statusMessage = nil
        Task {
            defer { checking = false }
            guard let json = await HelperProcess.check(arguments: ["--check-local"]) else {
                statusMessage = "The helper did not respond within 30 seconds."
                return
            }
            if let launchError = json["launch-error"] {
                statusMessage = "Could not run the check: \(launchError)"
            } else if json["configured"] == "false" {
                statusMessage = "No safe-mailbox credentials yet. Enable mirroring first."
            } else if json["imap"] == "ok" {
                statusMessage = "Safe mailbox is serving: \(json["messages"] ?? "0") messages."
            } else {
                statusMessage = "Safe mailbox check: \(json["imap"] ?? "unknown")"
            }
        }
    }

    func saveMainAddress() {
        settings.setMirrorMainAddress(mainAddress.isEmpty ? nil : mainAddress)
    }

    /// Adds `newAlias` after validation; returns user-facing copy on refusal.
    func addAlias() -> String? {
        let alias = newAlias.trimmingCharacters(in: .whitespaces)
        let effectiveMain = mainAddress.isEmpty ? (sourceAddress ?? "") : mainAddress
        if let error = MirrorConfig.aliasError(alias, mainAddress: effectiveMain) {
            return error
        }
        guard !aliases.contains(alias) else { return "Already listed." }
        aliases.append(alias)
        settings.setMirrorAliases(aliases)
        newAlias = ""
        return nil
    }

    func removeAlias(_ alias: String) {
        aliases.removeAll { $0 == alias }
        settings.setMirrorAliases(aliases)
    }

    /// Registers or unregisters BOTH agents: the mirror (writer) and imapd
    /// (server) are one feature to the user. First enable generates the
    /// agent credentials.
    func setEnabled(_ enable: Bool) {
        if enable { enabledAt = Date() }
        if enable, localCredentials == nil {
            let credentials = LocalIMAPCredentials.generate()
            do {
                try CredentialStore.saveLocalIMAP(credentials)
                localCredentials = credentials
            } catch {
                statusMessage = "Could not create safe-mailbox credentials: \(error)"
                return
            }
        }
        let mirror = SMAppService.agent(plistName: Self.agentPlistName)
        let imapd = SMAppService.agent(plistName: Self.imapdPlistName)
        // Never trust `status`: Background Task Management and launchd can
        // disagree (an enabled record with no loaded job — found live
        // 2026-08-26 after repeated reinstalls, but any interrupted
        // registration can produce it). A status-based skip then leaves the
        // job unloaded forever, and a plain unregister throws on the ghost.
        // Self-heal instead: enabling force-cycles unregister→register;
        // disabling reconciles a failed unregister by re-registering first.
        var problems: [String] = []
        for (name, agent) in [("mirror", mirror), ("local server", imapd)] {
            do {
                if enable {
                    try? agent.unregister()
                    try agent.register()
                } else {
                    do {
                        try agent.unregister()
                    } catch {
                        try? agent.register()
                        try agent.unregister()
                    }
                }
            } catch {
                problems.append("\(name): \(error.localizedDescription)")
            }
        }
        toggleError = problems.isEmpty
            ? nil
            : (enable
                ? "Could not fully enable the safe mailbox. "
                : "Could not fully disable the safe mailbox. ")
                + problems.joined(separator: " ")
        registration = mirror.status
        imapdRegistration = imapd.status
        // BTM reports status asynchronously; reconcile once it settles.
        Task {
            try? await Task.sleep(for: .seconds(2))
            self.refresh()
        }
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
