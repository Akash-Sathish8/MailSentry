import Foundation

/// What MailSentry persists about a flagged message — and the *only* thing it
/// persists. Never a full message body: excerpts are capped and sanitized, and
/// the fingerprint identifies the message without storing it.
public struct FindingRecord: Codable, Equatable, Sendable {
    /// Which enforcement point produced the record. v1 records predate the
    /// field and decode as `.mailExtension`.
    public enum Source: String, Codable, Sendable {
        case mailExtension = "mail-extension"
        case gateway
        /// Retired producer; kept so records it wrote still decode.
        case mirror
    }

    /// Bump when the on-disk shape changes; the app and extension are updated
    /// together but records outlive both.
    public var schemaVersion: Int
    /// The detection rule set (`MessageScanner.detectorSuiteVersion`) that
    /// produced this record. Absent on records written before the field
    /// existed; a nil here means "some suite before 2".
    public var detectorSuiteVersion: Int?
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
    public var source: Source

    public init(
        schemaVersion: Int = 3,
        detectorSuiteVersion: Int? = MessageScanner.detectorSuiteVersion,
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
        rawExcerpt: String?,
        source: Source = .mailExtension
    ) {
        self.schemaVersion = schemaVersion
        self.detectorSuiteVersion = detectorSuiteVersion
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
        self.source = source
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, detectorSuiteVersion, id, messageIDHeader, subject, sender, receivedAt, scannedAt
        case messageFingerprint, recommendedAction, findings
        case sanitizedEvidenceExcerpt, rawExcerpt, source
    }

    /// Custom decode so every record written before `source` existed (schema
    /// v1) still loads; an unrecognized future source value also degrades to
    /// `.mailExtension` rather than sinking the whole record.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        // Absent on schema-1/2 records: nil means "some suite before 2".
        detectorSuiteVersion = try container.decodeIfPresent(Int.self, forKey: .detectorSuiteVersion)
        id = try container.decode(UUID.self, forKey: .id)
        messageIDHeader = try container.decodeIfPresent(String.self, forKey: .messageIDHeader)
        subject = try container.decodeIfPresent(String.self, forKey: .subject)
        sender = try container.decodeIfPresent(String.self, forKey: .sender)
        receivedAt = try container.decodeIfPresent(Date.self, forKey: .receivedAt)
        scannedAt = try container.decode(Date.self, forKey: .scannedAt)
        messageFingerprint = try container.decode(String.self, forKey: .messageFingerprint)
        recommendedAction = try container.decode(RecommendedAction.self, forKey: .recommendedAction)
        findings = try container.decode([Finding].self, forKey: .findings)
        sanitizedEvidenceExcerpt = try container.decodeIfPresent(
            String.self, forKey: .sanitizedEvidenceExcerpt)
        rawExcerpt = try container.decodeIfPresent(String.self, forKey: .rawExcerpt)
        source = ((try? container.decodeIfPresent(Source.self, forKey: .source)) ?? nil)
            ?? .mailExtension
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
        scannedAt: Date = Date(),
        source: Source = .mailExtension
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
            rawExcerpt: rawExcerpt,
            source: source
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
