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

    // Agent-visibility config.
    var mainAddress = ""
    var aliases: [String] = []
    var newAlias = ""

    private(set) var sourceAddress: String?
    private(set) var registration: SMAppService.Status = .notRegistered
    private(set) var state: MirrorState?
    var statusMessage: String?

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

    func refresh() {
        sourceAddress = CredentialStore.load()?.account.emailAddress
        mainAddress = settings.mirrorMainAddress ?? ""
        aliases = settings.mirrorAliases
        registration = SMAppService.agent(plistName: Self.agentPlistName).status
        state = MirrorStateStore.appGroup()?.load()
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

    func setEnabled(_ enable: Bool) {
        let agent = SMAppService.agent(plistName: Self.agentPlistName)
        do {
            if enable {
                try agent.register()
            } else {
                try agent.unregister()
            }
        } catch {
            statusMessage = enable
                ? "Could not enable mirroring: \(error.localizedDescription)"
                : "Could not disable mirroring: \(error.localizedDescription)"
        }
        registration = agent.status
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
