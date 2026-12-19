import Foundation
import GatepostCore

/// What a defense said about one email.
public struct Decision: Codable, Sendable, Equatable {
    public var sampleID: String
    public var flagged: Bool
    /// Rule detectors that fired (empty for the semantic-only part).
    public var ruleDetectors: [String]
    /// The stored semantic state, when the semantic layer ran.
    public var semantic: ScrubbedMessage.Semantic?
    public var milliseconds: Int
}

/// Rules only: the five GatepostCore detectors, exactly as the gateway runs
/// them (full detector set, settings ignored). Flagged = any finding.
public struct RulesSubject: Sendable {
    public init() {}

    public func decide(_ sample: EvalSample) -> Decision {
        let start = ContinuousClock.now
        let (_, verdict, _) = MessageSanitizer().sanitize(raw: sample.raw)
        let ids = Array(Set(verdict.findings.map(\.detectorID))).sorted()
        return Decision(
            sampleID: sample.id, flagged: !ids.isEmpty, ruleDetectors: ids, semantic: nil,
            milliseconds: Self.ms(since: start))
    }

    static func ms(since start: ContinuousClock.Instant) -> Int {
        let d = start.duration(to: .now)
        return Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)
    }
}

/// Rules + the semantic layer, on the production path: the classifier reads
/// the scrubbed text (what an agent would have been served), and the message
/// counts as flagged when the rules fire OR `SemanticPolicy` would withhold it.
public struct RulesPlusSemanticSubject: Sendable {
    public var classifier: any InjectionClassifier
    public var threshold: Int

    public init(classifier: any InjectionClassifier, threshold: Int = SemanticPolicy.flagConfidence) {
        self.classifier = classifier
        self.threshold = threshold
    }

    public func decide(_ sample: EvalSample) async -> Decision {
        let start = ContinuousClock.now
        let (content, verdict, _) = MessageSanitizer().sanitize(raw: sample.raw)
        let ids = Array(Set(verdict.findings.map(\.detectorID))).sorted()
        // Same text the app classifies (ScrubbedMessage.classifierText).
        let semantic = await classifier.classify(
            subject: content.subject, body: Self.classifierText(content))
        let semanticFlag: Bool
        switch semantic {
        case .judged(let v): semanticFlag = SemanticPolicy.isFlag(v, threshold: threshold)
        case .unverified, .pending: semanticFlag = true
        case .skipped, .notRun: semanticFlag = false
        }
        return Decision(
            sampleID: sample.id, flagged: !ids.isEmpty || semanticFlag, ruleDetectors: ids,
            semantic: semantic, milliseconds: RulesSubject.ms(since: start))
    }

    static func classifierText(_ content: SanitizedContent) -> String {
        ScrubbedMessage(
            id: "m-0000000000000000", messageIDHeader: nil, receivedAt: nil,
            from: content.from, to: [], cc: [], subject: content.subject, body: content.bodyText,
            withheldReason: nil, tier: content.tier, removedContent: [], findings: [],
            attachments: content.attachments, semantic: .notRun, contentHash: "",
            storedAt: Date(), detectorSuiteVersion: 0
        ).classifierText
    }
}
