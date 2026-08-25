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

/// The safe-mailbox destination account. Deliberately NOT a `GatewayAccount`:
/// the mirror only ever APPENDs over IMAP, so an SMTP shape here would be
/// dead — and dishonest — data. (Side effect worth having: providers whose
/// submission the gateway can't speak yet, like iCloud and Outlook, are fully
/// supported as destinations.)
public struct MirrorDestination: Codable, Sendable, Equatable {
    public var emailAddress: String
    public var imapHost: String
    public var imapPort: UInt16

    public init(emailAddress: String, imapHost: String, imapPort: UInt16 = 993) {
        self.emailAddress = emailAddress
        self.imapHost = imapHost
        self.imapPort = imapPort
    }
}

/// Mailbox credentials live in the shared-access-group data-protection
/// keychain — never the app group container (spec rule). The app writes
/// during setup; the helper reads at launch. Two slots, one service name
/// each: the gateway (source) account and the safe-mailbox destination.
/// Not exercised by `swift test`: keychain access groups need a provisioned,
/// signed process, which is exactly what probes G1 and M0 validated on real
/// hardware.
public enum CredentialStore {
    public static let service = "com.akashsathish.mailsentry.gateway-account"
    public static let mirrorService = "com.akashsathish.mailsentry.mirror-destination"
    public static let accessGroup = "6LUH3937N2.com.akashsathish.mailsentry.shared"

    private struct Payload: Codable {
        var account: GatewayAccount
        var password: String
    }

    private struct MirrorPayload: Codable {
        var destination: MirrorDestination
        var password: String
    }

    // MARK: - Gateway (source) slot

    public static func save(account: GatewayAccount, password: String) throws {
        try writeItem(
            service: service,
            data: JSONEncoder().encode(Payload(account: account, password: password)))
    }

    public static func load() -> (account: GatewayAccount, password: String)? {
        guard let data = readItem(service: service),
              let payload = try? JSONDecoder().decode(Payload.self, from: data)
        else { return nil }
        return (payload.account, payload.password)
    }

    public static func delete() {
        deleteItem(service: service)
    }

    // MARK: - Mirror destination slot

    public static func saveMirrorDestination(_ destination: MirrorDestination, password: String) throws {
        try writeItem(
            service: mirrorService,
            data: JSONEncoder().encode(MirrorPayload(destination: destination, password: password)))
    }

    public static func loadMirrorDestination() -> (destination: MirrorDestination, password: String)? {
        guard let data = readItem(service: mirrorService),
              let payload = try? JSONDecoder().decode(MirrorPayload.self, from: data)
        else { return nil }
        return (payload.destination, payload.password)
    }

    public static func deleteMirrorDestination() {
        deleteItem(service: mirrorService)
    }

    // MARK: - Shared keychain plumbing

    private static func writeItem(service: String, data: Data) throws {
        deleteItem(service: service)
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

    private static func readItem(service: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccessGroup as String: accessGroup,
            kSecUseDataProtectionKeychain as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    private static func deleteItem(service: String) {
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
