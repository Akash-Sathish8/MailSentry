import Foundation
import Observation
import ServiceManagement
import GatepostCore
import GatewayCore

/// State for the Safe Mailbox settings tab: the destination credential slot,
/// the agent-visibility config, the launchd agent's registration (which IS
/// the enable switch — one source of truth, no shadow flag), and the mirror's
/// on-disk cycle state.
@Observable
final class MirrorModel {
    static let agentPlistName = "com.akashsathish.mailsentry.mirror.plist"

    // Destination form fields.
    var destinationEmail = ""
    var destinationPassword = ""
    var destinationIMAPHost = ""
    var destinationIMAPPort = "993"
    var destinationAppPasswordHint: String?
    private(set) var destinationConfigured = false

    // Agent-visibility config.
    var mainAddress = ""
    var aliases: [String] = []
    var newAlias = ""

    private(set) var sourceAddress: String?
    private(set) var registration: SMAppService.Status = .notRegistered
    private(set) var state: MirrorState?
    var statusMessage: String?
    var checking = false

    private let settings = Settings()

    /// The gateway (source) account address; nil when the gateway slot is
    /// gone — a state the tab must surface instead of pretending all is well.
    var sourceMissing: Bool { sourceAddress == nil }

    var canSave: Bool {
        destinationEmail.contains("@") && !destinationPassword.isEmpty
            && !destinationIMAPHost.isEmpty && UInt16(destinationIMAPPort) != nil
    }

    var canEnable: Bool {
        destinationConfigured && !sourceMissing && destinationError == nil
    }

    var destinationError: String? {
        guard let sourceAddress, destinationEmail.contains("@") else { return nil }
        return MirrorConfig.destinationError(source: sourceAddress, destination: destinationEmail)
    }

    var enabled: Bool {
        registration == .enabled || registration == .requiresApproval
    }

    func refresh() {
        sourceAddress = CredentialStore.load()?.account.emailAddress
        if let saved = CredentialStore.loadMirrorDestination() {
            destinationEmail = saved.destination.emailAddress
            destinationIMAPHost = saved.destination.imapHost
            destinationIMAPPort = String(saved.destination.imapPort)
            destinationConfigured = true
        }
        mainAddress = settings.mirrorMainAddress ?? ""
        aliases = settings.mirrorAliases
        registration = SMAppService.agent(plistName: Self.agentPlistName).status
        state = MirrorStateStore.appGroup()?.load()
    }

    func applyPreset() {
        guard let preset = KnownProviders.preset(forEmail: destinationEmail) else {
            destinationAppPasswordHint = nil
            return
        }
        destinationIMAPHost = preset.imapHost
        destinationIMAPPort = String(preset.imapPort)
        destinationAppPasswordHint = preset.appPasswordHint
    }

    func saveDestination() {
        guard let sourceAddress else {
            statusMessage = "Set up the gateway mail account first — the mirror copies from it."
            return
        }
        if let error = MirrorConfig.destinationError(
            source: sourceAddress, destination: destinationEmail) {
            statusMessage = error
            return
        }
        guard canSave, let port = UInt16(destinationIMAPPort) else {
            statusMessage = "Fill in the address, app password, server, and port first."
            return
        }
        do {
            try CredentialStore.saveMirrorDestination(
                MirrorDestination(
                    emailAddress: destinationEmail,
                    imapHost: destinationIMAPHost, imapPort: port),
                password: destinationPassword)
            destinationConfigured = true
            destinationPassword = ""
            statusMessage = "Saved to your keychain. Now hit Test Connection."
        } catch {
            statusMessage = "Keychain save failed: \(error)"
        }
    }

    func testConnection() {
        checking = true
        statusMessage = nil
        Task {
            guard let json = await HelperProcess.check(arguments: ["--check-mirror"]) else {
                statusMessage = "Check produced no result. See Console for helper logs."
                checking = false
                return
            }
            if json["configured"] == "false" {
                statusMessage = "No saved safe-mailbox account found by the helper."
            } else {
                statusMessage = "IMAP: \(json["imap"] ?? "unknown")"
            }
            checking = false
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
