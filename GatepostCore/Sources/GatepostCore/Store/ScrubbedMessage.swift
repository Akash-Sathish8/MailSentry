import Foundation

/// The agent-visible copy of one primary-address message, as the Mail
/// extension stores it. This is the only form in which message text is kept:
/// visible text after hidden content is removed, never raw bytes, headers
/// beyond the envelope, or attachment content.
public struct ScrubbedMessage: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    /// Result of the on-device semantic layer for this message.
    public enum Semantic: Codable, Equatable, Sendable {
        /// No semantic layer in this build.
        case notRun
        /// Stored, check not finished yet. Agents are not served the body
        /// until it finishes: a check that never completes must not fail open.
        case pending
        /// The layer could not run for a reason the sender cannot cause
        /// (model not installed, Apple Intelligence off). Rules still apply
        /// and mail flows; the brief requires the app keep working.
        case skipped(reason: String)
        /// The layer could not judge this message for a reason the sender CAN
        /// cause (guardrail trip, too long to check, timeout). Treated as
        /// suspicious: the body is withheld from agents.
        case unverified(reason: String)
        case judged(SemanticVerdict)
    }

    public struct FindingSummary: Codable, Equatable, Sendable {
        public var detectorID: String
        public var confidence: Confidence

        public init(detectorID: String, confidence: Confidence) {
            self.detectorID = detectorID
            self.confidence = confidence
        }
    }

    public var schemaVersion: Int
    /// Stable agent-facing id: `m-` + the first 16 hex digits of the raw
    /// fingerprint. Keyed on the bytes, not on Message-ID, so a sender who
    /// reuses another message's Message-ID cannot overwrite its stored copy.
    public var id: String
    public var messageIDHeader: String?
    public var receivedAt: Date?
    public var from: String?
    public var to: [String]
    public var cc: [String]
    public var subject: String?
    /// Scrubbed visible text. nil when the message is withheld from agents.
    public var body: String?
    /// Why the body is not offered to agents, if it is not.
    public var withheldReason: String?
    public var tier: SanitizedContent.Tier
    public var removedContent: [String]
    public var findings: [FindingSummary]
    public var attachments: [AttachmentInfo]
    public var semantic: Semantic
    /// SHA-256 hex over the normalized subject and body (see
    /// `ScrubbedMessage.normalizedContent`). Compares two read paths without
    /// comparing raw bytes.
    public var contentHash: String
    public var storedAt: Date
    public var detectorSuiteVersion: Int

    public init(
        schemaVersion: Int = ScrubbedMessage.currentSchemaVersion,
        id: String, messageIDHeader: String?, receivedAt: Date?, from: String?,
        to: [String], cc: [String], subject: String?, body: String?,
        withheldReason: String?, tier: SanitizedContent.Tier, removedContent: [String],
        findings: [FindingSummary], attachments: [AttachmentInfo], semantic: Semantic,
        contentHash: String, storedAt: Date,
        detectorSuiteVersion: Int = MessageScanner.detectorSuiteVersion
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.messageIDHeader = messageIDHeader
        self.receivedAt = receivedAt
        self.from = from
        self.to = to
        self.cc = cc
        self.subject = subject
        self.body = body
        self.withheldReason = withheldReason
        self.tier = tier
        self.removedContent = removedContent
        self.findings = findings
        self.attachments = attachments
        self.semantic = semantic
        self.contentHash = contentHash
        self.storedAt = storedAt
        self.detectorSuiteVersion = detectorSuiteVersion
    }

    /// Everything an agent is served that a sender wrote, for the semantic
    /// check: the body plus the sender's display name and attachment file
    /// names, which agents see too (v2 red-team finding: these were never
    /// scanned). The subject goes in separately.
    public var classifierText: String {
        var lines: [String] = []
        if let from, !from.isEmpty { lines.append("From: \(from)") }
        let names = attachments.compactMap(\.name).filter { !$0.isEmpty }
        if !names.isEmpty { lines.append("Attachments: " + names.joined(separator: ", ")) }
        lines.append("")
        lines.append(body ?? "")
        return lines.joined(separator: "\n")
    }

    /// The body an agent may read right now: nil when withheld, and nil
    /// while the semantic check is still pending (the text stays on disk so
    /// the check can finish, but no agent sees it first).
    public var agentBody: String? {
        semantic == .pending ? nil : body
    }

    /// Why an agent is not served the body, when it is not.
    public var agentWithheldReason: String? {
        guard agentBody == nil else { return nil }
        return withheldReason ?? SemanticPolicy.withholdReason(for: semantic) ?? "withheld"
    }

    public var isWithheld: Bool { agentBody == nil }

    /// Canonical text for hashing: NFC, LF line endings, runs of whitespace
    /// collapsed, trimmed. Two paths that render the same visible text the
    /// same way hash equal even if one kept CRLF or trailing spaces.
    public static func normalizedContent(subject: String?, body: String?) -> String {
        func normalize(_ text: String?) -> String {
            guard let text else { return "" }
            let nfc = text.precomposedStringWithCanonicalMapping
            return nfc.split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
        }
        return normalize(subject) + "\n" + normalize(body)
    }

    public static func contentHash(subject: String?, body: String?) -> String {
        SHA256.hexDigest(of: Data(normalizedContent(subject: subject, body: body).utf8))
    }
}
