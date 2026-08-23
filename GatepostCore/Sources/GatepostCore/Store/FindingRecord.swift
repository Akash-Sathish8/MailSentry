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
        let digest = SHA256.digest(of: raw)
        let fingerprint = digest.map { String(format: "%02x", $0) }.joined()
        let cappedFindings = Self.capEvidence(verdict.findings)
        let topFinding = cappedFindings.max { $0.confidence < $1.confidence }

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
            // Derived from the fingerprint, not random: the store keys files by
            // fingerprint and overwrites on rescan, so a stable id keeps the app's
            // list identity and open-detail selection from churning when Mail
            // re-invokes the handler for the same message.
            id: UUID(fingerprintDigest: digest),
            messageIDHeader: parsed.root.firstHeaderValue(named: "Message-ID"),
            subject: subject ?? parsed.root.decodedHeaderValue(named: "Subject"),
            sender: sender ?? parsed.root.decodedHeaderValue(named: "From"),
            receivedAt: receivedAt,
            scannedAt: scannedAt,
            messageFingerprint: fingerprint,
            recommendedAction: verdict.recommendedAction,
            findings: cappedFindings,
            sanitizedEvidenceExcerpt: topFinding?.evidenceExcerpt,
            rawExcerpt: rawExcerpt
        )
    }

    /// Keeps per-finding excerpts within a combined budget, highest confidence
    /// first; findings past the budget keep their span and summary but drop the
    /// message-derived excerpt text. Preserves the original finding order.
    private static func capEvidence(_ findings: [Finding]) -> [Finding] {
        var budget = EvidenceExcerpt.maxTotalPerRecord
        var keepExcerpt = Set<Int>()
        let byConfidence = findings.indices.sorted {
            findings[$0].confidence > findings[$1].confidence
        }
        for index in byConfidence {
            let length = findings[index].evidenceExcerpt?.count ?? 0
            if length <= budget {
                keepExcerpt.insert(index)
                budget -= length
            }
        }
        return findings.enumerated().map { index, finding in
            guard !keepExcerpt.contains(index) else { return finding }
            var trimmed = finding
            trimmed.evidenceExcerpt = nil
            return trimmed
        }
    }
}

private extension UUID {
    /// Builds a stable UUID from the first 16 bytes of a message digest.
    init(fingerprintDigest digest: [UInt8]) {
        var b = Array(digest.prefix(16))
        while b.count < 16 { b.append(0) }
        self = UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}
