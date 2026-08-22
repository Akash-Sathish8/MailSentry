import Foundation

/// How much trust a finding warrants.
///
/// The tiers drive both UI copy and the Mail action mapping (see `Verdict`).
/// `experimental` exists because the v1 `InstructionHeuristic` is regex-based
/// and known to be unreliable; it must never be presented as anything stronger.
public enum Confidence: String, Codable, Sendable, CaseIterable, Comparable {
    case experimental
    case medium
    case high

    private var rank: Int {
        switch self {
        case .experimental: return 0
        case .medium: return 1
        case .high: return 2
        }
    }

    public static func < (lhs: Confidence, rhs: Confidence) -> Bool {
        lhs.rank < rhs.rank
    }
}
