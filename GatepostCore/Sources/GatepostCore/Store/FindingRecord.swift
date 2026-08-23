import Foundation

/// What MailSentry persists about a flagged message — and the *only* thing it
/// persists. Never a full message body: excerpts are capped and sanitized, and
/// the fingerprint identifies the message without storing it.
public struct FindingRecord: Codable, Equatable, Sendable {
    /// Bump when the on-disk shape changes; the app and extension are updated
    /// together but records outlive both.
    public var schemaVersion: Int
    public var id: UUID
    public var messageIDHeader: String?
    public var subject: String?
    public var sender: String?
    public var receivedAt: Date?
    public var scannedAt: Date
    /// SHA-256 hex of the full raw message bytes (per spec).
    public var messageFingerprint: String
    public var recommendedAction: RecommendedAction
    public var findings: [Finding]
    /// Top finding's excerpt, for list rows.
    public var sanitizedEvidenceExcerpt: String?
    /// Sanitized window of the finding part's *pre-decode* bytes — the "raw
    /// MIME excerpt" the evidence view shows. Capped like every excerpt.
    public var rawExcerpt: String?

    public init(
        schemaVersion: Int = 1,
        id: UUID = UUID(),
        messageIDHeader: String?,
        subject: String?,
        sender: String?,
        receivedAt: Date?,
        scannedAt: Date,
        messageFingerprint: String,
        recommendedAction: RecommendedAction,
        findings: [Finding],
        sanitizedEvidenceExcerpt: String?,
        rawExcerpt: String?
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.messageIDHeader = messageIDHeader
        self.subject = subject
        self.sender = sender
        self.receivedAt = receivedAt
        self.scannedAt = scannedAt
        self.messageFingerprint = messageFingerprint
        self.recommendedAction = recommendedAction
        self.findings = findings
        self.sanitizedEvidenceExcerpt = sanitizedEvidenceExcerpt
        self.rawExcerpt = rawExcerpt
    }

    /// Builds the record for a scan that produced findings. Metadata arguments
    /// come from MailKit when available and win over parsed headers (Mail's
    /// values reflect the mailbox's view of the message).
    public static func make(
        raw: Data,
        parsed: ParsedMessage,
        verdict: Verdict,
        subject: String? = nil,
        sender: String? = nil,
        receivedAt: Date? = nil,
        scannedAt: Date = Date()
    ) -> FindingRecord {
        let topFinding = verdict.findings.max { $0.confidence < $1.confidence }

        var rawExcerpt: String?
        if let finding = topFinding,
           let part = parsed.part(atPath: finding.span.partPath) {
            // Transfer encodings make exact raw↔decoded offset mapping
            // impossible in general; the honest approximation is the head of
            // the part's wire bytes, sanitized like every other excerpt.
            let head = String(decoding: part.rawBody.prefix(2048), as: UTF8.self)
            let scalars = Array(head.unicodeScalars).prefix(EvidenceExcerpt.maxLength)
            rawExcerpt = EvidenceExcerpt.render(ArraySlice(scalars))
            if let excerpt = rawExcerpt, excerpt.count > EvidenceExcerpt.maxLength {
                rawExcerpt = String(excerpt.prefix(EvidenceExcerpt.maxLength))
            }
        }

        return FindingRecord(
            messageIDHeader: parsed.root.firstHeaderValue(named: "Message-ID"),
            subject: subject ?? parsed.root.decodedHeaderValue(named: "Subject"),
            sender: sender ?? parsed.root.decodedHeaderValue(named: "From"),
            receivedAt: receivedAt,
            scannedAt: scannedAt,
            messageFingerprint: SHA256.hexDigest(of: raw),
            recommendedAction: verdict.recommendedAction,
            findings: verdict.findings,
            sanitizedEvidenceExcerpt: topFinding?.evidenceExcerpt,
            rawExcerpt: rawExcerpt
        )
    }
}
