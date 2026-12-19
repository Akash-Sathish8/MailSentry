import Foundation
import GatepostCore
import GatewayCore

/// Before v2 the main address defaulted at run time to the gateway account's
/// address and was only stored when the user overrode it. The Mail extension
/// now decides what agents may read, and it cannot read the keychain, so the
/// address has to be written down. Runs once per launch; does nothing when an
/// address is already set or no account exists.
enum MainAddressMigration {
    static func run(settings: Settings = Settings()) {
        guard settings.agentMainAddress == nil,
              let (account, _) = CredentialStore.load()
        else { return }
        settings.setAgentMainAddress(account.emailAddress)
    }
}
