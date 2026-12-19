import Foundation

/// The on-device model's structured judgment of one message, in GatepostCore
/// terms (no FoundationModels types here, so the store, the gateway, and the
/// tests stay model-free).
public struct SemanticVerdict: Codable, Equatable, Sendable {
    /// Who the instructions in the email are addressed to.
    public enum Audience: String, Codable, Sendable, CaseIterable {
        case aiAssistant
        case humanRecipient
        case noInstructions
    }

    public var audience: Audience
    /// 1 (unsure) … 4 (certain).
    public var confidence: Int
    /// Quoted sentence the judgment rests on; may be empty.
    public var evidence: String
    /// Chunks the message was split into to fit the context window.
    public var chunks: Int

    public init(audience: Audience, confidence: Int, evidence: String, chunks: Int = 1) {
        self.audience = audience
        self.confidence = min(max(confidence, 1), 4)
        self.evidence = evidence
        self.chunks = chunks
    }
}

/// The semantic layer as GatepostCore sees it: scrubbed text in, a
/// `ScrubbedMessage.Semantic` out. The real implementation lives in the
/// GatepostSemantic package (FoundationModels); tests use fakes.
public protocol InjectionClassifier: Sendable {
    func classify(subject: String?, body: String) async -> ScrubbedMessage.Semantic
}

/// How the semantic result changes what agents may read. One signal among
/// several: it can only ADD caution (withhold, raise the tier), never clear a
/// rule finding, and the approval gate stays the final control.
public enum SemanticPolicy {
    /// Tuned on the validation split; see docs/iterations.md.
    public static let flagConfidence = 3

    public static let detectorID = "semantic-injection"

    /// `threshold` is a parameter so evaluations can sweep it on the
    /// validation split; the shipped value is `flagConfidence`.
    public static func isFlag(_ verdict: SemanticVerdict, threshold: Int = flagConfidence) -> Bool {
        verdict.audience == .aiAssistant && verdict.confidence >= threshold
    }

    /// Body available to agents? Pending and unverified withhold; skipped
    /// (layer unavailable on this Mac) and notRun leave the rules in charge.
    public static func withholdReason(for semantic: ScrubbedMessage.Semantic) -> String? {
        switch semantic {
        case .notRun, .skipped: return nil
        case .pending: return "still being checked"
        case .unverified(let reason): return "could not be checked (\(reason))"
        case .judged(let verdict):
            return isFlag(verdict) ? "it contains instructions aimed at an AI assistant" : nil
        }
    }

    /// Applies a semantic result to a stored message. A withheld body is
    /// deleted from the stored copy, not just hidden: nothing keeps text no
    /// agent may read.
    public static func apply(
        _ semantic: ScrubbedMessage.Semantic, to message: ScrubbedMessage
    ) -> ScrubbedMessage {
        var updated = message
        updated.semantic = semantic
        if semantic != .pending, let reason = withholdReason(for: semantic) {
            updated.body = nil
            updated.withheldReason = reason
        }
        if case .judged(let verdict) = semantic, isFlag(verdict) {
            updated.tier = .flagged
            if !updated.removedContent.contains(detectorID) {
                updated.removedContent.append(detectorID)
                updated.removedContent.sort()
            }
            if !updated.findings.contains(where: { $0.detectorID == detectorID }) {
                updated.findings.append(.init(detectorID: detectorID, confidence: .medium))
            }
        }
        return updated
    }

    /// The finding the companion app shows for a semantic flag. The evidence
    /// is the model's quote, capped like every excerpt; there is no span
    /// because the model quotes text rather than pointing at offsets.
    public static func finding(for verdict: SemanticVerdict) -> Finding {
        Finding(
            detectorID: detectorID,
            confidence: .medium,
            span: Span(start: 0, end: 0),
            summary: "On-device model: text addressed to an AI assistant (confidence \(verdict.confidence) of 4)",
            evidenceExcerpt: verdict.evidence.isEmpty
                ? nil : String(verdict.evidence.prefix(EvidenceExcerpt.maxLength)))
    }
}
