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
    var statusMessage: String?
    var checking = false

    private let settings = Settings()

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
        // Register/unregister each agent independently and idempotently: a
        // failure (or no-op) on one must never strand the other half-way —
        // one already-registered agent used to abort the whole enable and
        // leave the server unregistered (found live 2026-08-26).
        var problems: [String] = []
        for (name, agent) in [("mirror", mirror), ("local server", imapd)] {
            let active = agent.status == .enabled || agent.status == .requiresApproval
            do {
                if enable, !active {
                    try agent.register()
                } else if !enable, active {
                    try agent.unregister()
                }
            } catch {
                problems.append("\(name): \(error.localizedDescription)")
            }
        }
        if !problems.isEmpty {
            statusMessage = (enable
                ? "Could not fully enable the safe mailbox. "
                : "Could not fully disable the safe mailbox. ")
                + problems.joined(separator: " ")
        }
        registration = mirror.status
        imapdRegistration = imapd.status
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
