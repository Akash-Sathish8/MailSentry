import Foundation

/// Raw message → the scrubbed copy agents may read, or a reason it is not
/// kept. Runs inside the Mail extension; pure so every rule is testable.
///
/// `semanticPending`: the caller will run the on-device check next, so the
/// copy is stored as pending and served to no agent until the check finishes.
///
/// Fail closed throughout: no main address configured, unattributable
/// recipients, or an unparseable message all mean "not stored".
public struct MessageScrubber: Sendable {
    public enum Outcome: Equatable, Sendable {
        case stored(ScrubbedMessage)
        /// Not addressed to the main address (alias, BCC, other account).
        case privateMail
        /// No main address set: agents see nothing until the user chooses one.
        case noMainAddress
        /// The parser could not produce trustworthy text.
        case notAnalyzable
    }

    public init() {}

    public func scrub(
        raw: Data, receivedAt: Date?, mainAddress: String?,
        semanticPending: Bool = false, now: Date = Date()
    ) -> Outcome {
        guard let mainAddress, !mainAddress.isEmpty else { return .noMainAddress }
        let (content, verdict, parsed) = MessageSanitizer().sanitize(raw: raw)
        let attribution = AddressAttribution(mainAddress: mainAddress)
        guard attribution.isAttributed(headers: parsed.root.headers) else { return .privateMail }
        guard !content.notAnalyzable else { return .notAnalyzable }

        let headers = parsed.root.headers
        func addresses(_ name: String) -> [String] {
            headers.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                .flatMap { AddressAttribution.addresses(inHeaderValue: $0.value) }
        }

        let fingerprint = SHA256.hexDigest(of: raw)
        let body = content.bodyText ?? ""
        return .stored(
            ScrubbedMessage(
                id: "m-" + fingerprint.prefix(16),
                messageIDHeader: parsed.root.firstHeaderValue(named: "Message-ID")?
                    .trimmingCharacters(in: .whitespaces),
                receivedAt: receivedAt ?? Self.dateHeader(parsed),
                from: content.from,
                to: addresses("To"),
                cc: addresses("Cc"),
                subject: content.subject,
                body: body,
                withheldReason: nil,
                tier: content.tier,
                removedContent: content.removedContent,
                findings: verdict.findings.map {
                    .init(detectorID: $0.detectorID, confidence: $0.confidence)
                },
                attachments: content.attachments,
                semantic: semanticPending ? .pending : .notRun,
                contentHash: ScrubbedMessage.contentHash(subject: content.subject, body: body),
                storedAt: now))
    }

    private static func dateHeader(_ parsed: ParsedMessage) -> Date? {
        guard let value = parsed.root.firstHeaderValue(named: "Date") else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm Z"] {
            formatter.dateFormat = format
            let trimmed = value.components(separatedBy: " (").first?
                .trimmingCharacters(in: .whitespaces) ?? value
            if let date = formatter.date(from: trimmed) { return date }
        }
        return nil
    }
}
