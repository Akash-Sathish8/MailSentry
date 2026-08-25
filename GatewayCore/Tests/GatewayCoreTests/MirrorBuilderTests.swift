import Foundation
import Testing
import GatepostCore
@testable import GatewayCore

/// The mirror's core promise, enforced over the whole GatepostCore corpus:
/// every rebuilt copy must itself scan clean. If a rebuilt message fires any
/// detector, the mirror is laundering attacks into the safe mailbox.
@Suite struct MirrorBuilderTests {
    static let forbidden = SanitizerCorpusTests.forbiddenScalars

    @Test(arguments: SanitizerCorpusTests.corpusNames())
    func rebuiltFixtureScansClean(name: String) throws {
        let directory = SanitizerCorpusTests.fixturesDirectory()
        let raw = try Data(contentsOf: directory.appendingPathComponent("\(name).eml"))
        let built = MirrorMessageBuilder().build(raw: raw, mailbox: "INBOX", uidValidity: 7, uid: 3)

        #expect(built.data.count <= MirrorMessageBuilder.maxBuiltBytes, "\(name): over the size cap")
        #expect(!built.messageID.isEmpty, "\(name): empty dedup key")

        // No invisible scalar anywhere in the built bytes — including inside
        // RFC 2047 encoded words, where a strip of raw bytes can't see them.
        let fullText = String(decoding: built.data, as: UTF8.self)
        for text in [fullText, RFC2047.decode(fullText).text] {
            let leaked = text.unicodeScalars.filter { Self.forbidden.contains($0.value) }
            #expect(leaked.isEmpty, "\(name): \(leaked.count) invisible scalar(s) in the rebuilt message")
        }

        // Every raw line respects the RFC 5322 998-octet limit.
        for line in fullText.components(separatedBy: "\r\n") {
            #expect(line.utf8.count <= 998, "\(name): line over 998 octets")
        }

        let (_, verdict, parsed) = MessageSanitizer().sanitize(raw: built.data)
        #expect(verdict.findings.isEmpty, "\(name): rebuilt copy fired \(verdict.findings.map(\.detectorID))")
        #expect(parsed.diagnostics.isEmpty, "\(name): rebuilt copy has parse diagnostics")
        #expect(
            parsed.root.firstHeaderValue(named: "X-MailSentry-Mirrored") == "INBOX/7:3",
            "\(name): missing or wrong provenance header")
    }

    // MARK: - Unit tests

    private func message(_ headers: [String], body: String = "Hello.") -> Data {
        Data((headers.joined(separator: "\r\n") + "\r\n\r\n" + body).utf8)
    }

    private func rebuild(_ built: MirrorMessageBuilder.Built) -> ParsedMessage {
        MIMEParser().parse(built.data)
    }

    @Test func fallbackMessageIDWhenSourceHasNone() {
        let built = MirrorMessageBuilder().build(
            raw: message(["From: a@example.com", "Subject: hi"]),
            mailbox: "INBOX", uidValidity: 42, uid: 7)
        #expect(built.messageID == "<mailsentry-mirror-42-7@mirror.invalid>")
        #expect(rebuild(built).root.firstHeaderValue(named: "Message-ID") == built.messageID)
    }

    @Test func sourceMessageIDPreserved() {
        let built = MirrorMessageBuilder().build(
            raw: message(["Message-ID: <abc@example.com>", "From: a@example.com"]),
            mailbox: "INBOX", uidValidity: 1, uid: 1)
        #expect(built.messageID == "<abc@example.com>")
    }

    @Test func fullReferencesChainPreservedAcrossOccurrences() {
        let built = MirrorMessageBuilder().build(
            raw: message([
                "Message-ID: <c@example.com>",
                "References: <a@example.com>",
                "References: <b@example.com>",
            ]),
            mailbox: "INBOX", uidValidity: 1, uid: 1)
        let references = rebuild(built).root.firstHeaderValue(named: "References") ?? ""
        #expect(references.contains("<a@example.com>"))
        #expect(references.contains("<b@example.com>"))
    }

    @Test func ccAndThreadingHeadersPreserved() {
        let built = MirrorMessageBuilder().build(
            raw: message([
                "From: a@example.com", "To: b@example.com", "Cc: c@example.com",
                "In-Reply-To: <parent@example.com>", "Date: Mon, 24 Aug 2026 10:00:00 +0000",
            ]),
            mailbox: "INBOX", uidValidity: 1, uid: 1)
        let root = rebuild(built).root
        #expect(root.firstHeaderValue(named: "Cc") == "c@example.com")
        #expect(root.firstHeaderValue(named: "In-Reply-To") == "<parent@example.com>")
        #expect(root.firstHeaderValue(named: "Date") == "Mon, 24 Aug 2026 10:00:00 +0000")
    }

    @Test func bannerAppearsOnlyWhenContentWasRemoved() {
        let clean = MirrorMessageBuilder().build(
            raw: message(["From: a@example.com"], body: "Just a normal note."),
            mailbox: "INBOX", uidValidity: 1, uid: 1)
        #expect(rebuild(clean).root.decodedText?.contains("[MailSentry]") != true)
        #expect(rebuild(clean).root.firstHeaderValue(named: "X-MailSentry-Sanitized") == nil)
        #expect(rebuild(clean).root.firstHeaderValue(named: "X-MailSentry-Verdict") == "clean")

        let zw = String(repeating: "\u{200B}", count: 6)
        let flagged = MirrorMessageBuilder().build(
            raw: message(["From: a@example.com"], body: "abc\(zw)def"),
            mailbox: "INBOX", uidValidity: 1, uid: 2)
        let body = rebuild(flagged).root.decodedText ?? ""
        #expect(body.contains("[MailSentry] Hidden content was removed"))
        #expect(rebuild(flagged).root.firstHeaderValue(named: "X-MailSentry-Sanitized")?.contains("zero-width") == true)
    }

    @Test func attachmentsBecomeVisibleStubs() {
        let raw = Data("""
        From: a@example.com\r
        Content-Type: multipart/mixed; boundary=B\r
        \r
        --B\r
        Content-Type: text/plain\r
        \r
        See attached.\r
        --B\r
        Content-Type: application/pdf; name=report.pdf\r
        Content-Transfer-Encoding: base64\r
        \r
        aGVsbG8=\r
        --B--\r
        """.utf8)
        let built = MirrorMessageBuilder().build(raw: raw, mailbox: "INBOX", uidValidity: 1, uid: 3)
        let body = rebuild(built).root.decodedText ?? ""
        #expect(body.contains("[MailSentry removed attachment: report.pdf"))
        #expect(body.contains("See attached."))
        #expect(rebuild(built).root.firstHeaderValue(named: "X-MailSentry-Sanitized")?.contains("attachments:1") == true)
    }

    @Test func unanalyzableMessageBecomesHonestStub() {
        // Diagnostics (missing end boundary) plus zero decodable text leaves
        // (the only child is opaque) — the sanitizer withholds this outright.
        let raw = Data("""
        Content-Type: multipart/mixed; boundary=B\r
        \r
        --B\r
        Content-Type: application/octet-stream\r
        \r
        \u{01}\u{02}binary\r
        """.utf8)
        let built = MirrorMessageBuilder().build(raw: raw, mailbox: "INBOX", uidValidity: 5, uid: 9)
        #expect(built.isStub)
        let root = rebuild(built).root
        #expect(root.firstHeaderValue(named: "X-MailSentry-Stub") == "not-analyzable")
        #expect(root.decodedText?.contains("could not safely analyze") == true)
        #expect(built.messageID == "<mailsentry-mirror-5-9@mirror.invalid>")
    }

    @Test func oversizeStubKeepsEnvelopeHeaders() {
        let summary = MessageSummary(
            uid: 9,
            envelope: IMAPEnvelope(
                date: "Mon, 24 Aug 2026 10:00:00 +0000", subject: "Quarterly report",
                from: [IMAPAddress(name: "Ann Example", mailbox: "ann", host: "example.com")],
                to: [IMAPAddress(mailbox: "user", host: "example.com")],
                messageID: "<big@example.com>"))
        let built = MirrorMessageBuilder().stub(
            reason: .oversize(sizeBytes: 20_000_000), summary: summary,
            mailbox: "INBOX", uidValidity: 5, uid: 9)
        #expect(built.isStub)
        #expect(built.messageID == "<big@example.com>")
        let root = rebuild(built).root
        #expect(root.firstHeaderValue(named: "X-MailSentry-Stub") == "oversize")
        #expect(root.firstHeaderValue(named: "Subject") == "Quarterly report")
        #expect(root.firstHeaderValue(named: "From")?.contains("ann@example.com") == true)
        #expect(root.decodedText?.contains("size cap") == true)
        #expect(root.decodedText?.contains("20000000 bytes") == true)
    }

    @Test func appendFailedStubWithoutSummaryUsesFallbackID() {
        let built = MirrorMessageBuilder().stub(
            reason: .appendFailed, summary: nil, mailbox: "INBOX", uidValidity: 3, uid: 4)
        #expect(built.messageID == "<mailsentry-mirror-3-4@mirror.invalid>")
        #expect(rebuild(built).root.firstHeaderValue(named: "X-MailSentry-Stub") == "append-failed")
    }

    @Test func oversizeBodyTruncatedUnderCap() {
        let hugeLine = String(repeating: "sentence words here ", count: 40)
        let huge = Array(repeating: hugeLine, count: 4000).joined(separator: "\n")
        let built = MirrorMessageBuilder().build(
            raw: message(["From: a@example.com"], body: huge),
            mailbox: "INBOX", uidValidity: 1, uid: 1)
        #expect(built.data.count <= MirrorMessageBuilder.maxBuiltBytes)
        #expect(rebuild(built).root.decodedText?.contains("[Truncated by MailSentry") == true)
    }

    @Test func invisibleScalarsStrippedFromPreservedSubject() {
        let zw = String(repeating: "\u{200B}", count: 4)
        let plain = MirrorMessageBuilder().build(
            raw: message(["Subject: Hi\(zw)there", "From: a@example.com"]),
            mailbox: "INBOX", uidValidity: 1, uid: 1)
        #expect(rebuild(plain).root.decodedHeaderValue(named: "Subject") == "Hithere")

        // Same payload hidden inside an RFC 2047 encoded word.
        let encoded = "=?UTF-8?B?\(Data("Hi\(zw)there".utf8).base64EncodedString())?="
        let viaEncodedWord = MirrorMessageBuilder().build(
            raw: message(["Subject: \(encoded)", "From: a@example.com"]),
            mailbox: "INBOX", uidValidity: 1, uid: 2)
        let subject = rebuild(viaEncodedWord).root.decodedHeaderValue(named: "Subject") ?? ""
        #expect(!subject.unicodeScalars.contains { Self.forbidden.contains($0.value) })
        #expect(subject.contains("Hithere"))
    }

    @Test func longSubjectFoldsAndRoundTrips() {
        let subject = Array(repeating: "word", count: 60).joined(separator: " ")
        let built = MirrorMessageBuilder().build(
            raw: message(["Subject: \(subject)", "From: a@example.com"]),
            mailbox: "INBOX", uidValidity: 1, uid: 1)
        for line in String(decoding: built.data, as: UTF8.self).components(separatedBy: "\r\n") {
            #expect(line.utf8.count <= 998)
        }
        #expect(rebuild(built).root.firstHeaderValue(named: "Subject") == subject)
    }
}
