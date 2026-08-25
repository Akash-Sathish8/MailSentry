import Foundation
import GatepostCore

/// Rebuilds one source message as the clean text/plain copy the mirror
/// APPENDs into the safe mailbox.
///
/// Threading headers are preserved as data (Message-ID, In-Reply-To, the full
/// References chain, raw Subject/From/To/Cc/Date) so agent replies thread
/// correctly in the real world. Everything else is rebuilt from the sanitized
/// visible text. Never throws: unanalyzable input becomes an honest stub —
/// fail closed, never silently skip a message.
public struct MirrorMessageBuilder: Sendable {
    /// Built copies are capped well below any provider APPEND limit.
    public static let maxBuiltBytes = 1_048_576

    public struct Built: Sendable {
        public var data: Data
        /// Preserved source Message-ID, or the deterministic fallback — the
        /// crash-recovery dedup key either way.
        public var messageID: String
        public var tier: SanitizedContent.Tier
        public var verdict: Verdict
        public var isStub: Bool
    }

    public enum StubReason: Sendable {
        case oversize(sizeBytes: Int?)
        case appendFailed
    }

    public init() {}

    public func build(raw: Data, mailbox: String, uidValidity: Int, uid: Int) -> Built {
        let (content, verdict, parsed) = MessageSanitizer().sanitize(raw: raw)
        let messageID = Self.preservedID(parsed.root.firstHeaderValue(named: "Message-ID"))
            ?? Self.fallbackMessageID(uidValidity: uidValidity, uid: uid)

        var headers: [String] = []
        if let date = Self.cleaned(parsed.root.firstHeaderValue(named: "Date")) {
            headers.append(Self.folded("Date", date))
        }
        for name in ["From", "To", "Cc"] {
            if let value = Self.cleanedAddressHeader(parsed.root.firstHeaderValue(named: name)) {
                headers.append(Self.folded(name, value))
            }
        }
        if let subject = Self.cleanedSubject(parsed.root.firstHeaderValue(named: "Subject")) {
            headers.append(Self.folded("Subject", subject))
        }
        headers.append(Self.folded("Message-ID", messageID))
        if let inReplyTo = Self.cleaned(parsed.root.firstHeaderValue(named: "In-Reply-To")) {
            headers.append(Self.folded("In-Reply-To", inReplyTo))
        }
        // The full chain across every References occurrence; Gmail threads on it.
        let references = parsed.root.headers
            .filter { $0.name.caseInsensitiveCompare("References") == .orderedSame }
            .compactMap { Self.cleaned($0.value) }
        if !references.isEmpty {
            headers.append(Self.folded("References", references.joined(separator: " ")))
        }

        headers.append("X-MailSentry-Mirrored: \(GatewayMessageID.format(mailbox: mailbox, uidValidity: uidValidity, uid: uid))")
        headers.append("X-MailSentry-Verdict: \(content.tier.rawValue)")
        var sanitizedParts = content.removedContent.sorted()
        if !content.attachments.isEmpty {
            sanitizedParts.append("attachments:\(content.attachments.count)")
        }
        if !sanitizedParts.isEmpty {
            headers.append(Self.folded("X-MailSentry-Sanitized", sanitizedParts.joined(separator: ", ")))
        }
        if content.notAnalyzable {
            headers.append("X-MailSentry-Stub: not-analyzable")
        }

        var bodyLines: [String] = []
        if !content.removedContent.isEmpty {
            bodyLines.append("[MailSentry] Hidden content was removed from this copy. The original message is in your real inbox.")
            bodyLines.append("")
        }
        for attachment in content.attachments {
            let name = attachment.name ?? attachment.mediaType ?? "unnamed"
            bodyLines.append("[MailSentry removed attachment: \(name) (\(attachment.sizeBytes) bytes)]")
        }
        if !content.attachments.isEmpty { bodyLines.append("") }
        if content.notAnalyzable {
            bodyLines.append("MailSentry could not safely analyze this message, so its content was not copied. The original message is in your real inbox.")
        } else if let text = content.bodyText {
            bodyLines.append(text)
        }

        return Built(
            data: Self.assemble(headers: headers, bodyText: bodyLines.joined(separator: "\n")),
            messageID: messageID,
            tier: content.notAnalyzable ? .suspect : content.tier,
            verdict: verdict,
            isStub: content.notAnalyzable)
    }

    /// Stub for messages whose raw bytes were never fetched (oversize) or
    /// whose sanitized copy could not be delivered. Headers come from the
    /// ENVELOPE summary; no scan happened, so no verdict header is emitted.
    public func stub(
        reason: StubReason, summary: MessageSummary?,
        mailbox: String, uidValidity: Int, uid: Int
    ) -> Built {
        let envelope = summary?.envelope
        let messageID = Self.preservedID(envelope?.messageID)
            ?? Self.fallbackMessageID(uidValidity: uidValidity, uid: uid)

        var headers: [String] = []
        if let date = Self.cleaned(envelope?.date) { headers.append(Self.folded("Date", date)) }
        if let from = Self.formatted(addresses: envelope?.from) { headers.append(Self.folded("From", from)) }
        if let to = Self.formatted(addresses: envelope?.to) { headers.append(Self.folded("To", to)) }
        if let subject = Self.cleanedSubject(envelope?.subject) { headers.append(Self.folded("Subject", subject)) }
        headers.append(Self.folded("Message-ID", messageID))
        if let inReplyTo = Self.cleaned(envelope?.inReplyTo) {
            headers.append(Self.folded("In-Reply-To", inReplyTo))
        }
        headers.append("X-MailSentry-Mirrored: \(GatewayMessageID.format(mailbox: mailbox, uidValidity: uidValidity, uid: uid))")

        let body: String
        switch reason {
        case .oversize(let sizeBytes):
            headers.append("X-MailSentry-Stub: oversize")
            let size = sizeBytes.map { " (\($0) bytes)" } ?? ""
            body = "This message\(size) was larger than the mirror's size cap and its content was not copied. The original message is in your real inbox."
        case .appendFailed:
            headers.append("X-MailSentry-Stub: append-failed")
            body = "MailSentry could not deliver the sanitized copy of this message after repeated attempts. The original message is in your real inbox."
        }

        return Built(
            data: Self.assemble(headers: headers, bodyText: body),
            messageID: messageID,
            tier: .suspect,
            verdict: Verdict(),
            isStub: true)
    }

    // MARK: - Header hygiene

    static func fallbackMessageID(uidValidity: Int, uid: Int) -> String {
        "<mailsentry-mirror-\(uidValidity)-\(uid)@mirror.invalid>"
    }

    private static func preservedID(_ value: String?) -> String? {
        guard let cleaned = cleaned(value), cleaned.contains("@") else { return nil }
        return cleaned
    }

    /// Header values are data, but hostile data: strip control characters AND
    /// the invisible-scalar set. Detectors only scan body text leaves, so a
    /// zero-width payload in a preserved Subject would otherwise ride into the
    /// safe mailbox undetected — the exact attack class this product exists for.
    static func cleaned(_ value: String?) -> String? {
        guard let value else { return nil }
        let scalars = value.unicodeScalars
            .map { $0.value == 0x09 ? Unicode.Scalar(0x20)! : $0 }
            .filter { $0.value >= 0x20 && $0.value != 0x7F && !InvisibleCharacters.isInvisible($0) }
        let result = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        return result.isEmpty ? nil : result
    }

    /// Subjects are decoded first so invisible scalars can't hide inside
    /// RFC 2047 encoded words, then re-encoded through the outbound encoder.
    private static func cleanedSubject(_ value: String?) -> String? {
        guard let raw = cleaned(value) else { return nil }
        guard let decoded = cleaned(RFC2047.decode(raw).text) else { return nil }
        return RFC5322Builder.encodedSubject(String(decoded.prefix(500)))
    }

    /// Address headers keep their raw (cleaned) form when the decoded text is
    /// non-ASCII: re-encoding display names would mean re-parsing address
    /// lists, and 8-bit header bytes are not universally accepted. When the
    /// decoded form is pure ASCII it is preferred, so encoded words can't
    /// smuggle invisible scalars past the strip.
    private static func cleanedAddressHeader(_ value: String?) -> String? {
        guard let raw = cleaned(value) else { return nil }
        guard let decoded = cleaned(RFC2047.decode(raw).text),
              decoded.unicodeScalars.allSatisfy({ $0.isASCII })
        else { return raw }
        return decoded
    }

    private static func formatted(addresses: [IMAPAddress]?) -> String? {
        guard let addresses, !addresses.isEmpty else { return nil }
        let parts = addresses.compactMap { address -> String? in
            guard let email = address.email.flatMap({ cleaned($0) }) else { return nil }
            guard let name = address.name.flatMap({ cleaned(RFC2047.decode($0).text) }),
                  name.unicodeScalars.allSatisfy({ $0.isASCII })
            else { return email }
            let quoted = name.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "")
            return "\"\(quoted)\" <\(email)>"
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// Folds at spaces to stay under the RFC 5322 998-octet line limit.
    /// Unbreakable tokens beyond 900 characters are truncated — nothing
    /// legitimate in a mail header is that long without a space.
    static func folded(_ name: String, _ value: String) -> String {
        var lines: [String] = []
        var current = "\(name):"
        var lineHasToken = false
        for token in value.split(separator: " ") {
            let token = String(token.prefix(900))
            if lineHasToken && current.count + token.count + 1 > 76 {
                lines.append(current)
                current = " \(token)"
            } else {
                current += " \(token)"
            }
            lineHasToken = true
        }
        lines.append(current)
        return lines.joined(separator: "\r\n")
    }

    // MARK: - Assembly

    private static func assemble(headers: [String], bodyText: String) -> Data {
        var allHeaders = headers
        allHeaders.append("MIME-Version: 1.0")
        allHeaders.append("Content-Type: text/plain; charset=utf-8")
        allHeaders.append("Content-Transfer-Encoding: quoted-printable")
        let headerData = Data(allHeaders.joined(separator: "\r\n").utf8)

        // Quoted-printable expands at most ~3.12x (=XX plus soft breaks);
        // budgeting at 4x keeps the cap safe without a second encoding pass.
        let budget = (Self.maxBuiltBytes - headerData.count - 64) / 4
        var text = bodyText
        if text.utf8.count > budget {
            var truncated = ""
            var used = 0
            for scalar in text.unicodeScalars {
                let size = String(scalar).utf8.count
                if used + size > budget { break }
                truncated.unicodeScalars.append(scalar)
                used += size
            }
            text = truncated + "\n[Truncated by MailSentry: the original message exceeded the mirror size cap.]"
        }

        var out = headerData
        out.append(contentsOf: Data("\r\n\r\n".utf8))
        out.append(RFC5322Builder.quotedPrintable(text))
        return out
    }
}
