import Foundation

/// The Mail extension's agent read path, as two testable steps so the adapter
/// stays a thin translation layer:
///
/// 1. `admit` (before Mail gets its decision): scrub, attribute, store. If the
///    semantic layer will run, the copy is stored as pending, which no agent is
///    served.
/// 2. `check` (after Mail has its decision, so Mail never waits on a model):
///    classify, apply the policy, save, and record a finding the companion app
///    shows when the layer flags the message.
///
/// The classifier is injected; GatepostCore never imports FoundationModels.
public struct AgentMailIntake: Sendable {
    public enum Admission: Equatable, Sendable {
        /// Stored; run `check` next when `needsCheck` is true.
        case stored(ScrubbedMessage, needsCheck: Bool)
        /// Same bytes already stored and finished checking; nothing to do.
        case alreadyStored
        case notStored(reason: String)

        /// Short code for the diagnostic log (no message content).
        public var logCode: String {
            switch self {
            case .stored(_, let needsCheck): return needsCheck ? "pending" : "yes"
            case .alreadyStored: return "already"
            case .notStored(let reason): return reason
            }
        }
    }

    public var messages: MessageStore
    public var findings: FindingStore?
    /// nil when no semantic layer is wired in (tests, or a build without it).
    public var classifier: (any InjectionClassifier)?
    /// Set when the layer exists but cannot run on this Mac; stored as
    /// `.skipped(reason)` so the app can say why.
    public var unavailableReason: String?

    public init(
        messages: MessageStore, findings: FindingStore? = nil,
        classifier: (any InjectionClassifier)? = nil, unavailableReason: String? = nil
    ) {
        self.messages = messages
        self.findings = findings
        self.classifier = classifier
        self.unavailableReason = unavailableReason
    }

    public func admit(
        raw: Data, receivedAt: Date?, mainAddress: String?, now: Date = Date()
    ) -> Admission {
        let willCheck = classifier != nil && unavailableReason == nil
        let outcome = MessageScrubber().scrub(
            raw: raw, receivedAt: receivedAt, mainAddress: mainAddress,
            semanticPending: willCheck, now: now)
        switch outcome {
        case .privateMail: return .notStored(reason: "private")
        case .noMainAddress: return .notStored(reason: "no-main-address")
        case .notAnalyzable: return .notStored(reason: "not-analyzable")
        case .stored(var message):
            // Mail re-runs the handler for the same bytes (bursts of hundreds
            // have been seen). A finished copy from the same rule set stays.
            if let existing = messages.load(id: message.id), existing.semantic != .pending,
               existing.detectorSuiteVersion == message.detectorSuiteVersion {
                return .alreadyStored
            }
            if classifier != nil, let unavailableReason {
                message.semantic = .skipped(reason: unavailableReason)
            }
            do {
                try messages.save(message)
            } catch {
                return .notStored(reason: "save-failed")
            }
            return .stored(message, needsCheck: willCheck)
        }
    }

    /// Runs the semantic layer on a pending copy and saves the result. When it
    /// flags, a FindingRecord is written too (rule findings + the semantic one)
    /// so the user sees the message and the evidence in MailSentry.
    @discardableResult
    public func check(
        _ message: ScrubbedMessage, raw: Data, parsed: ParsedMessage, ruleVerdict: Verdict,
        subject: String?, sender: String?, receivedAt: Date?
    ) async -> ScrubbedMessage.Semantic {
        guard let classifier else { return message.semantic }
        let semantic = await classifier.classify(subject: message.subject, body: message.classifierText)
        let updated = SemanticPolicy.apply(semantic, to: message)
        try? messages.save(updated)

        if case .judged(let verdict) = semantic, SemanticPolicy.isFlag(verdict), let findings {
            var combined = ruleVerdict
            combined.findings.append(SemanticPolicy.finding(for: verdict))
            try? findings.save(FindingRecord.make(
                raw: raw, parsed: parsed, verdict: combined,
                subject: subject, sender: sender, receivedAt: receivedAt))
        }
        return semantic
    }
}
