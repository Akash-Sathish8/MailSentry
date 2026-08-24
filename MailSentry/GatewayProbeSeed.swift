#if DEBUG
import Foundation
import Security

// G1 probe support, deleted after the feasibility decision: seeds the shared
// keychain access group with an item the MailSentryGateway probe reads from a
// Claude-Desktop-launched process. Exercises the app-writes/helper-reads path
// the real credential store will use.
enum GatewayProbeSeed {
    static let service = "com.akashsathish.mailsentry.gateway-probe"
    static let accessGroup = "6LUH3937N2.com.akashsathish.mailsentry.shared"

    static func seedIfNeeded() {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccessGroup as String: accessGroup,
            kSecUseDataProtectionKeychain as String: true,
        ]
        var query = base
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess { return }
        var add = base
        add[kSecValueData as String] = Data("probe-seed".utf8)
        let status = SecItemAdd(add as CFDictionary, nil)
        NSLog("GatewayProbeSeed: SecItemAdd status %d", status)
    }
}
#endif
