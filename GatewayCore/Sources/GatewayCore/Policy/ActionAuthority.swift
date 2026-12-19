import CryptoKit
import Foundation
import GatepostCore

/// Proof that a decision came from the MailSentry app, not from a file an
/// agent with a shell wrote into the app group (D16). The key lives in the
/// shared keychain access group, which only MailSentry's signed app and
/// gateway can read; the app group container is readable and writable by
/// anything running as the user.
public struct ActionSigner: Sendable {
    let key: SymmetricKey

    public init(key: SymmetricKey) { self.key = key }

    public func sign(_ message: String) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key))
            .base64EncodedString()
    }

    public func verify(_ signature: String?, for message: String) -> Bool {
        guard let signature, let mac = Data(base64Encoded: signature) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: Data(message.utf8), using: key)
    }
}

/// The signing key in the shared keychain group. The app creates it the
/// first time it needs to sign; the gateway only reads it, so a gateway
/// with no key refuses every action (fail closed).
/// Not exercised by `swift test` (keychain groups need a signed process).
public enum ActionSigningKey {
    static let service = "com.akashsathish.mailsentry.action-signing-key"

    public static func load() -> ActionSigner? {
        CredentialStore.readItem(service: service).map { ActionSigner(key: SymmetricKey(data: $0)) }
    }

    public static func loadOrCreate() throws -> ActionSigner {
        if let signer = load() { return signer }
        let key = SymmetricKey(size: .bits256)
        try CredentialStore.writeItem(service: service, data: key.withUnsafeBytes { Data($0) })
        return ActionSigner(key: key)
    }
}

// MARK: - Approvals

extension PendingAction {
    /// What an approval signature covers: this action, exactly as the user
    /// saw it. Changing the recipients, body or target message afterwards
    /// breaks the signature.
    public var approvalMessage: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let kindBytes = (try? encoder.encode(kind)) ?? Data()
        let digest = SHA256.hash(data: kindBytes).map { String(format: "%02x", $0) }.joined()
        return "approve|\(id.uuidString)|\(digest)|\(Int(expiresAt.timeIntervalSince1970))"
    }
}

// MARK: - Action unlock

/// "Allow agent actions" (plan §3). Off unless the user switched it on in
/// the app: the action tools are hidden and refused while it is off. It ends
/// on its own after `expiresAt` or after `maxActions` requests, whichever
/// comes first, so a forgotten switch does not stay open.
public struct ActionUnlock: Codable, Sendable, Equatable {
    public static let defaultMinutes = 15
    public static let defaultMaxActions = 10

    public var id: UUID
    public var grantedAt: Date
    public var expiresAt: Date
    public var maxActions: Int
    public var signature: String?

    public init(grantedAt: Date, minutes: Int = defaultMinutes, maxActions: Int = defaultMaxActions) {
        self.id = UUID()
        self.grantedAt = grantedAt
        self.expiresAt = grantedAt.addingTimeInterval(Double(minutes) * 60)
        self.maxActions = maxActions
    }

    public var message: String {
        "unlock|\(id.uuidString)|\(Int(grantedAt.timeIntervalSince1970))|\(Int(expiresAt.timeIntervalSince1970))|\(maxActions)"
    }
}

public struct ActionUnlockStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) { self.fileURL = fileURL }

    public static func appGroup() -> ActionUnlockStore? {
        AppGroup.gatewayDirectory.map {
            ActionUnlockStore(fileURL: $0.appendingPathComponent("ActionUnlock.json"))
        }
    }

    /// App side.
    @discardableResult
    public func grant(
        signer: ActionSigner, now: Date = Date(),
        minutes: Int = ActionUnlock.defaultMinutes, maxActions: Int = ActionUnlock.defaultMaxActions
    ) throws -> ActionUnlock {
        var unlock = ActionUnlock(grantedAt: now, minutes: minutes, maxActions: maxActions)
        unlock.signature = signer.sign(unlock.message)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(unlock).write(to: fileURL, options: .atomic)
        return unlock
    }

    public func revoke() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// The unlock as written, signed or not (the app shows its countdown).
    public func load() -> ActionUnlock? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ActionUnlock.self, from: data)
    }

    /// Gateway side: a validly signed, unexpired unlock with requests left.
    /// Anything else, including no key, is "locked".
    public func active(
        verifier: ActionSigner?, queue: ApprovalQueue?, now: Date = Date()
    ) -> ActionUnlock? {
        guard let verifier, let unlock = load(),
              verifier.verify(unlock.signature, for: unlock.message),
              unlock.grantedAt <= now.addingTimeInterval(60), now < unlock.expiresAt
        else { return nil }
        let used = queue?.loadAll().filter { $0.createdAt >= unlock.grantedAt }.count ?? 0
        return used < unlock.maxActions ? unlock : nil
    }
}
