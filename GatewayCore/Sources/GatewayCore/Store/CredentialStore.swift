import Foundation
import Security

public struct GatewayAccount: Codable, Sendable, Equatable {
    public var emailAddress: String
    public var displayName: String?
    public var imapHost: String
    public var imapPort: UInt16
    public var smtpHost: String
    public var smtpPort: UInt16

    public init(
        emailAddress: String, displayName: String? = nil,
        imapHost: String, imapPort: UInt16 = 993,
        smtpHost: String, smtpPort: UInt16 = 465
    ) {
        self.emailAddress = emailAddress
        self.displayName = displayName
        self.imapHost = imapHost
        self.imapPort = imapPort
        self.smtpHost = smtpHost
        self.smtpPort = smtpPort
    }
}

/// Mailbox credentials live in the shared-access-group data-protection
/// keychain — never the app group container (spec rule). The app writes
/// during setup; the helper reads at launch. Not exercised by `swift test`:
/// keychain access groups need a provisioned, signed process, which is
/// exactly what probe G1 validates on real hardware.
public enum CredentialStore {
    public static let service = "com.akashsathish.mailsentry.gateway-account"
    public static let accessGroup = "6LUH3937N2.com.akashsathish.mailsentry.shared"

    private struct Payload: Codable {
        var account: GatewayAccount
        var password: String
    }

    public static func save(account: GatewayAccount, password: String) throws {
        let data = try JSONEncoder().encode(Payload(account: account, password: password))
        delete()
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccessGroup as String: accessGroup,
            kSecUseDataProtectionKeychain as String: true,
            kSecValueData as String: data,
        ]
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw TransportError("keychain write failed: OSStatus \(status)")
        }
    }

    public static func load() -> (account: GatewayAccount, password: String)? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccessGroup as String: accessGroup,
            kSecUseDataProtectionKeychain as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let payload = try? JSONDecoder().decode(Payload.self, from: data)
        else { return nil }
        return (payload.account, payload.password)
    }

    public static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccessGroup as String: accessGroup,
            kSecUseDataProtectionKeychain as String: true,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

public struct ProviderPreset: Sendable, Equatable {
    public var imapHost: String
    public var imapPort: UInt16
    public var smtpHost: String
    public var smtpPort: UInt16
    /// False when the provider submits only via 587 STARTTLS, which v2.0
    /// doesn't speak yet — reading works, sending is disabled honestly.
    public var sendSupported: Bool
    public var appPasswordHint: String
}

public enum KnownProviders {
    public static func preset(forEmail email: String) -> ProviderPreset? {
        guard let domain = email.split(separator: "@").last?.lowercased() else { return nil }
        switch domain {
        case "gmail.com", "googlemail.com":
            return ProviderPreset(
                imapHost: "imap.gmail.com", imapPort: 993,
                smtpHost: "smtp.gmail.com", smtpPort: 465, sendSupported: true,
                appPasswordHint: "Google Account → Security → App passwords (requires 2-step verification).")
        case "icloud.com", "me.com", "mac.com":
            return ProviderPreset(
                imapHost: "imap.mail.me.com", imapPort: 993,
                smtpHost: "smtp.mail.me.com", smtpPort: 587, sendSupported: false,
                appPasswordHint: "account.apple.com → Sign-In and Security → App-Specific Passwords.")
        case "yahoo.com":
            return ProviderPreset(
                imapHost: "imap.mail.yahoo.com", imapPort: 993,
                smtpHost: "smtp.mail.yahoo.com", smtpPort: 465, sendSupported: true,
                appPasswordHint: "Yahoo Account Security → Generate app password.")
        case "fastmail.com", "fastmail.fm":
            return ProviderPreset(
                imapHost: "imap.fastmail.com", imapPort: 993,
                smtpHost: "smtp.fastmail.com", smtpPort: 465, sendSupported: true,
                appPasswordHint: "Fastmail Settings → Privacy & Security → App passwords.")
        case "outlook.com", "hotmail.com", "live.com":
            return ProviderPreset(
                imapHost: "outlook.office365.com", imapPort: 993,
                smtpHost: "smtp-mail.outlook.com", smtpPort: 587, sendSupported: false,
                appPasswordHint: "Microsoft account → Security → App passwords.")
        default:
            return nil
        }
    }
}
