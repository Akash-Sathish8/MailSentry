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

    public static let gatewayReadsFromServerKey = "gateway.readsFromServer"

    /// v2 default (false): agents read the Mail extension's scrubbed store,
    /// which needs no password. true: the pre-v2 path, reading the mail
    /// server over IMAP with the gateway account (also sees older mail).
    public var gatewayReadsFromServer: Bool {
        defaults.bool(forKey: Self.gatewayReadsFromServerKey)
    }

    public func setGatewayReadsFromServer(_ value: Bool) {
        defaults.set(value, forKey: Self.gatewayReadsFromServerKey)
    }

    // MARK: - Agent visibility (private-alias channel)

    /// Stored key predates the rename; changing it would silently drop a saved
    /// override and change which mail agents can see.
    public static let agentMainAddressKey = "mirror.mainAddress"

    /// The one address agents may see mail for. nil (unset/empty) falls back
    /// to the connected account's address at the call site.
    public var agentMainAddress: String? {
        let value = defaults.string(forKey: Self.agentMainAddressKey)?
            .trimmingCharacters(in: .whitespaces)
        return value?.isEmpty == false ? value : nil
    }

    public func setAgentMainAddress(_ address: String?) {
        let trimmed = address?.trimmingCharacters(in: .whitespaces)
        if let trimmed, !trimmed.isEmpty {
            defaults.set(trimmed, forKey: Self.agentMainAddressKey)
        } else {
            defaults.removeObject(forKey: Self.agentMainAddressKey)
        }
    }
}
