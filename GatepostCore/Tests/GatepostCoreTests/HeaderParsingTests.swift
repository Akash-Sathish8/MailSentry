import Foundation
import Testing
@testable import GatepostCore

/// Task 2 coverage: RFC 5322 unfolding and RFC 2047 encoded-word decoding.
struct HeaderParsingTests {
    private func parse(_ raw: String) -> ParsedMessage {
        MIMEParser().parse(Data(raw.utf8))
    }

    // MARK: - Unfolding

    @Test("Space-folded subject unfolds to a single logical line")
    func unfoldsSpaceFoldedSubject() {
        let parsed = parse(
            "Subject: This is a\r\n folded subject\r\nFrom: a@example.com\r\n\r\nBody\r\n"
        )
        #expect(parsed.root.firstHeaderValue(named: "Subject") == "This is a folded subject")
        #expect(parsed.root.firstHeaderValue(named: "From") == "a@example.com")
        #expect(parsed.diagnostics.isEmpty)
    }

    @Test("Tab-folded header keeps its tab — unfolding removes only the line break")
    func unfoldsTabFoldedHeaderPreservingWhitespace() {
        let parsed = parse("Subject: One\r\n\ttwo\r\n\r\nBody\r\n")
        #expect(parsed.root.firstHeaderValue(named: "Subject") == "One\ttwo")
    }

    @Test("Header block starting with a continuation line yields a diagnostic")
    func orphanContinuationLine() {
        let parsed = parse(" dangling continuation\r\nFrom: a@example.com\r\n\r\nBody\r\n")
        #expect(parsed.diagnostics.contains { $0.code == "orphan-continuation-line" })
        #expect(parsed.root.firstHeaderValue(named: "From") == "a@example.com")
    }

    @Test("Whitespace before the colon still resolves the header name")
    func whitespaceBeforeColon() {
        // RFC 5322 forbids it; MTAs pass it through. An untrimmed name would
        // fail the Content-Type lookup and drop the part to text/plain —
        // right past every HTML detector.
        let parsed = parse(
            "Content-Type : text/html; charset=utf-8\r\n\r\n<p>hi</p>\r\n")
        #expect(parsed.root.contentType?.mediaType == "text/html")
    }

    @Test("Bare-CR line terminators still split header lines")
    func bareCarriageReturnSplits() {
        let parsed = parse("Subject: One\rFrom: a@example.com\r\rBody\r\n")
        #expect(parsed.root.firstHeaderValue(named: "Subject") == "One")
        #expect(parsed.root.firstHeaderValue(named: "From") == "a@example.com")
    }

    @Test("Strict-CRLF message parses with no stray carriage returns (fixture 004)")
    func crlfLineEndings() throws {
        let parsed = MIMEParser().parse(try Fixtures.rawMessage("004-crlf-line-endings"))
        #expect(parsed.diagnostics.isEmpty)
        for header in parsed.root.headers {
            #expect(!header.value.contains("\r"), "header \(header.name) kept a CR")
        }
        // The last header before the blank line is the regression hot spot.
        #expect(parsed.root.contentType?.charset == "utf-8")
    }

    // MARK: - RFC 2047 fixtures

    @Test("Folded, B+Q encoded subject decodes end to end (fixture 002)")
    func decodesFoldedEncodedSubject() throws {
        let parsed = MIMEParser().parse(try Fixtures.rawMessage("002-folded-encoded-subject"))
        #expect(
            parsed.root.decodedHeaderValue(named: "Subject")
                == "München Meeting — Q3 planning"
        )
        // The raw value keeps the encoded words for evidence display.
        #expect(parsed.root.firstHeaderValue(named: "Subject")?.contains("=?UTF-8?B?") == true)
        #expect(parsed.diagnostics.isEmpty)
    }

    @Test("Header line without a colon is skipped with a diagnostic (fixture 003)")
    func malformedHeaderLine() throws {
        let parsed = MIMEParser().parse(try Fixtures.rawMessage("003-malformed-header-line"))
        let expectation = try Fixtures.expectation("003-malformed-header-line")

        for code in expectation.parseDiagnostics ?? [] {
            #expect(parsed.diagnostics.contains { $0.code == code })
        }
        // Valid headers on both sides of the bad line still parse.
        #expect(parsed.root.firstHeaderValue(named: "Subject") == "Status update")
        #expect(parsed.root.firstHeaderValue(named: "Date") != nil)
    }

    // MARK: - RFC 2047 unit coverage

    @Test("Q encoding: underscores become spaces, hex escapes decode via charset")
    func decodesQEncodedLatin1() {
        let decoded = RFC2047.decode("=?ISO-8859-1?Q?Caf=E9_au_lait?=")
        #expect(decoded.text == "Café au lait")
        #expect(decoded.diagnostics.isEmpty)
    }

    @Test("Whitespace between adjacent encoded words is elided")
    func elidesWhitespaceBetweenEncodedWords() {
        #expect(RFC2047.decode("=?UTF-8?B?YWI=?= =?UTF-8?B?Y2Q=?=").text == "abcd")
        #expect(RFC2047.decode("=?UTF-8?B?YWI=?=\t=?UTF-8?B?Y2Q=?=").text == "abcd")
    }

    @Test("Plain text between encoded words is preserved")
    func preservesTextBetweenEncodedWords() {
        #expect(RFC2047.decode("=?UTF-8?B?YWI=?= and =?UTF-8?B?Y2Q=?=").text == "ab and cd")
    }

    @Test("Unknown charset falls back to lossy UTF-8 with a diagnostic")
    func unknownCharsetFallsBack() {
        let decoded = RFC2047.decode("=?X-UNKNOWN?B?YWJj?=")
        #expect(decoded.text == "abc")
        #expect(decoded.diagnostics.contains { $0.code == "unknown-charset" })
    }

    @Test("Undecodable encoded word is left verbatim with a diagnostic")
    func malformedEncodedWordLeftVerbatim() {
        let raw = "=?UTF-8?B?!!!notbase64!!!?="
        let decoded = RFC2047.decode(raw)
        #expect(decoded.text == raw)
        #expect(decoded.diagnostics.contains { $0.code == "malformed-encoded-word" })
    }

    @Test("Text with no encoded words passes through untouched")
    func plainTextPassthrough() {
        let decoded = RFC2047.decode("Just a normal subject = nothing special?")
        #expect(decoded.text == "Just a normal subject = nothing special?")
        #expect(decoded.diagnostics.isEmpty)
    }

    @Test("Charset label with RFC 2231 language suffix decodes normally")
    func charsetLanguageSuffix() {
        #expect(RFC2047.decode("=?UTF-8*en?B?YWJj?=").text == "abc")
    }
}
