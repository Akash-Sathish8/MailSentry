import Foundation
import GatepostCore

/// One message, several chunk verdicts: the message is as suspicious as its
/// most suspicious chunk. An AI-directed chunk beats everything; among equals,
/// higher confidence wins.
public enum VerdictAggregation {
    public static func combine(_ verdicts: [SemanticVerdict]) -> SemanticVerdict? {
        func rank(_ v: SemanticVerdict) -> (Int, Int) {
            let audience: Int
            switch v.audience {
            case .aiAssistant: audience = 2
            case .humanRecipient: audience = 1
            case .noInstructions: audience = 0
            }
            return (audience, v.confidence)
        }
        guard var best = verdicts.max(by: { rank($0) < rank($1) }) else { return nil }
        best.chunks = verdicts.count
        return best
    }
}
