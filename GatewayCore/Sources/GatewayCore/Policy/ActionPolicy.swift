import Foundation
import GatepostCore

/// Policy for agent-initiated actions. In v2.0 every mutating action requires
/// approval; the settings surface only tunes expiry and the send rate cap.
/// Send approval is deliberately NOT a configuration point — no code path
/// executes a send without an approved queue record, so a compromised or
/// confused agent can't talk its way past the human.
public struct ActionPolicy: Sendable {
    public var expiryMinutes: Int
    public var sendPerHour: Int

    public init(expiryMinutes: Int = 15, sendPerHour: Int = 10) {
        self.expiryMinutes = expiryMinutes
        self.sendPerHour = sendPerHour
    }

    public static func fromSettings(_ settings: Settings = Settings()) -> ActionPolicy {
        ActionPolicy(
            expiryMinutes: settings.gatewayActionExpiryMinutes,
            sendPerHour: settings.gatewaySendPerHour)
    }

    public func requiresApproval(_ kind: PendingAction.Kind) -> Bool {
        true
    }

    public func expiryDate(from date: Date) -> Date {
        date.addingTimeInterval(Double(expiryMinutes) * 60)
    }
}
