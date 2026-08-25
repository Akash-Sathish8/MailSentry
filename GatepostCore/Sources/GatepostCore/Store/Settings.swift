import Foundation

/// Settings shared between app and extension via app-group UserDefaults.
///
/// v1 has exactly one behavioral setting: junk-move ("automatic quarantine" in
/// user-facing copy), default OFF per spec. Until the settings UI lands
/// post-review it is togglable only via `defaults write` on the suite.
public struct Settings: Sendable {
    public static let junkMoveEnabledKey = "junkMoveEnabled"
    public static let retentionDaysKey = "retentionDays"

    /// nil suite falls back to the standard defaults — used by tests with
    /// throwaway suite names, never in production.
    public let suiteName: String?

    public init(suiteName: String? = AppGroup.identifier) {
        self.suiteName = suiteName
    }

    private var defaults: UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    public var junkMoveEnabled: Bool {
        defaults.bool(forKey: Self.junkMoveEnabledKey) // unset → false, the spec default
    }

    public func setJunkMoveEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.junkMoveEnabledKey)
    }

    /// Retention window in days; nil (unset or non-positive) = keep forever.
    /// Spec offers 7/30/forever; the store treats any positive value uniformly.
    public var retentionDays: Int? {
        let value = defaults.integer(forKey: Self.retentionDaysKey)
        return value > 0 ? value : nil
    }

    public func setRetentionDays(_ days: Int?) {
        defaults.set(days ?? 0, forKey: Self.retentionDaysKey)
    }

    // MARK: - Per-detector toggles

    public static func detectorEnabledKey(_ id: String) -> String {
        "detector.\(id).enabled"
    }

    /// A detector is on unless the user explicitly turned it off. The unset case
    /// must read as `true` — plain `bool(forKey:)` returns false for a missing
    /// key, which would silently disable every detector on a fresh install.
    public func isDetectorEnabled(_ id: String) -> Bool {
        let key = Self.detectorEnabledKey(id)
        return defaults.object(forKey: key) == nil ? true : defaults.bool(forKey: key)
    }

    public func setDetectorEnabled(_ id: String, _ enabled: Bool) {
        defaults.set(enabled, forKey: Self.detectorEnabledKey(id))
    }

    // MARK: - Gateway (v2)

    public static let gatewayActionExpiryMinutesKey = "gateway.actionExpiryMinutes"
    public static let gatewaySendPerHourKey = "gateway.sendPerHour"

    /// How long a pending agent action waits for approval before expiring.
    public var gatewayActionExpiryMinutes: Int {
        let value = defaults.integer(forKey: Self.gatewayActionExpiryMinutesKey)
        return value > 0 ? value : 15
    }

    public func setGatewayActionExpiryMinutes(_ minutes: Int) {
        defaults.set(minutes, forKey: Self.gatewayActionExpiryMinutesKey)
    }

    /// Backstop send rate even with approval; there is no "unlimited" value.
    public var gatewaySendPerHour: Int {
        let value = defaults.integer(forKey: Self.gatewaySendPerHourKey)
        return value > 0 ? value : 10
    }

    public func setGatewaySendPerHour(_ perHour: Int) {
        defaults.set(perHour, forKey: Self.gatewaySendPerHourKey)
    }

    // MARK: - Agent visibility (private-alias channel)

    public static let mirrorMainAddressKey = "mirror.mainAddress"
    public static let mirrorAliasesKey = "mirror.aliases"

    /// The one address agents may see mail for. nil (unset/empty) falls back
    /// to the connected account's address at the call site.
    public var mirrorMainAddress: String? {
        let value = defaults.string(forKey: Self.mirrorMainAddressKey)?
            .trimmingCharacters(in: .whitespaces)
        return value?.isEmpty == false ? value : nil
    }

    public func setMirrorMainAddress(_ address: String?) {
        let trimmed = address?.trimmingCharacters(in: .whitespaces)
        if let trimmed, !trimmed.isEmpty {
            defaults.set(trimmed, forKey: Self.mirrorMainAddressKey)
        } else {
            defaults.removeObject(forKey: Self.mirrorMainAddressKey)
        }
    }

    /// Known private aliases — labeling and setup validation only; the
    /// default-private rule keeps unlisted aliases private too.
    public var mirrorAliases: [String] {
        defaults.stringArray(forKey: Self.mirrorAliasesKey) ?? []
    }

    public func setMirrorAliases(_ aliases: [String]) {
        defaults.set(aliases, forKey: Self.mirrorAliasesKey)
    }

    // MARK: - Local safe-mailbox server

    public static let mirrorLocalPortKey = "mirror.localPort"
    public static let mirrorLocalPortDefault: UInt16 = 1143

    /// Port the local safe-mailbox IMAP server listens on (127.0.0.1 only).
    /// Not a secret — the credential is; UserDefaults keeps it readable by
    /// the app and both helper modes.
    public var mirrorLocalPort: UInt16 {
        let stored = defaults.integer(forKey: Self.mirrorLocalPortKey)
        guard stored > 0, stored <= 65535 else { return Self.mirrorLocalPortDefault }
        return UInt16(stored)
    }

    public func setMirrorLocalPort(_ port: UInt16?) {
        if let port {
            defaults.set(Int(port), forKey: Self.mirrorLocalPortKey)
        } else {
            defaults.removeObject(forKey: Self.mirrorLocalPortKey)
        }
    }
}
