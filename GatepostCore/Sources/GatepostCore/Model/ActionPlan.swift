import Foundation

/// The Mail-facing consequence of a verdict, as pure data. The extension maps
/// this 1:1 to MEMessageAction values; keeping the mapping here means the junk
/// gate and tier rules are covered by `swift test`, not just manual Mail runs.
public struct ActionPlan: Equatable, Sendable {
    public enum Tint: String, Sendable {
        case red
        case orange
    }

    public var tint: Tint?
    public var flag: Bool
    public var moveToJunk: Bool

    public init(tint: Tint?, flag: Bool, moveToJunk: Bool) {
        self.tint = tint
        self.flag = flag
        self.moveToJunk = moveToJunk
    }

    /// Spec mapping: high → red + flag (junk only behind the default-off
    /// setting); medium/experimental → orange only; clean → nothing. Junk-move
    /// never applies below high confidence regardless of the setting.
    public static func make(verdict: Verdict, junkMoveEnabled: Bool) -> ActionPlan {
        switch verdict.recommendedAction {
        case .markDangerous:
            return ActionPlan(tint: .red, flag: true, moveToJunk: junkMoveEnabled)
        case .markSuspicious:
            return ActionPlan(tint: .orange, flag: false, moveToJunk: false)
        case .none:
            return ActionPlan(tint: nil, flag: false, moveToJunk: false)
        }
    }
}
