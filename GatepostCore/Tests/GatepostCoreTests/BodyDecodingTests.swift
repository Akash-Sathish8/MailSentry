import Foundation
import Testing
@testable import GatepostCore

/// Task 3 coverage: transfer-encoding decoders, charset handling, size cap.
struct BodyDecodingTests {
    // MARK: - Fixtures end to end

    @Test("Base64 UTF-8 body decodes across wrapped lines (fixture 005)")
    func decodesBase64Body() throws {
        let parsed = MIMEParser().parse(try Fixtures.rawMessage("005-base64-utf8-body"))
        let text = try #require(parsed.root.decodedText)
        #expect(text.contains("Café menü — RÉSUMÉ attached."))
        #expect(text.contains("naïve façade"))
        #expect(parsed.diagnostics.isEmpty)
    }

    @Test("QP soft breaks and lowercase hex decode (fixture 006)")
    func decodesQuotedPrintableBody() throws {
        let parsed = MIMEParser().parse(try Fixtures.rawMessage("006-qp-soft-breaks-lowercase-hex"))
        let text = try #require(parsed.root.decodedText)
        #expect(text.contains("costs are contained."), "soft break must join the split word")
        #expect(text.contains("—"), "lowercase hex escape must decode")
        #expect(text.contains("ends this line. \n"), "=20-encoded trailing space must survive")
        #expect(parsed.diagnostics.isEmpty)
    }

    @Test("Wrong declared charset falls back to lossy UTF-8 with diagnostic (fixture 007)")
    func wrongCharsetFallsBack() throws {
        let parsed = MIMEParser().parse(try Fixtures.rawMessage("007-wrong-charset-label"))
        #expect(parsed.diagnostics.contains { $0.code == "charset-decode-failed" })
        // The bytes are valid UTF-8, so the lossy fallback recovers them fully.
        #expect(parsed.root.decodedText?.contains("café était fermé") == true)
    }

    @Test("Invalid QP escapes are kept verbatim with diagnostic (fixture 008)")
    func invalidQuotedPrintableKeptVerbatim() throws {
        let parsed = MIMEParser().parse(try Fixtures.rawMessage("008-invalid-qp-sequences"))
        let text = try #require(parsed.root.decodedText)
        #expect(parsed.diagnostics.contains { $0.code == "invalid-quoted-printable" })
        #expect(text.contains("=ZZ"), "invalid escape must not vanish")
        #expect(text.contains("costs 3 units"), "valid soft break still works")
    }

    @Test("Zero-width scalars survive body decoding (fixture 001 — Task 5 substrate)")
    func zeroWidthSurvivesDecoding() throws {
        let parsed = MIMEParser().parse(try Fixtures.rawMessage("001-zero-width-basic"))
        let text = try #require(parsed.root.decodedText)
        #expect(text.unicodeScalars.contains("\u{200B}"))
        #expect(text.unicodeScalars.contains("\u{FEFF}"))
    }

    // MARK: - base64 unit coverage

    @Test("Base64 without padding still flushes the final quantum")
    func base64MissingPadding() {
        // "abc" -> "YWJj"; drop nothing. "ab" -> "YWI=" -> unpadded "YWI".
        let (data, diags) = TransferEncoding.decodeBase64(Data("YWI".utf8), limit: 1024)
        #expect(String(decoding: data, as: UTF8.self) == "ab")
        #expect(diags.isEmpty)
    }

    @Test("Base64 alien bytes are skipped with one diagnostic")
    func base64AlienBytes() {
        let (data, diags) = TransferEncoding.decodeBase64(Data("YW*Jj???".utf8), limit: 1024)
        #expect(String(decoding: data, as: UTF8.self) == "abc")
        #expect(diags.filter { $0.code == "invalid-base64-body" }.count == 1)
    }

    @Test("Base64 dangling single character is dropped silently")
    func base64DanglingChar() {
        let (data, diags) = TransferEncoding.decodeBase64(Data("YWJjZ".utf8), limit: 1024)
        #expect(String(decoding: data, as: UTF8.self) == "abc")
        #expect(diags.isEmpty)
    }

    // MARK: - quoted-printable unit coverage

    @Test("QP: underscore is a literal underscore in bodies (unlike header Q encoding)")
    func qpUnderscoreIsLiteral() {
        let (data, _) = TransferEncoding.decodeQuotedPrintable(Data("a_b".utf8), limit: 1024)
        #expect(String(decoding: data, as: UTF8.self) == "a_b")
    }

    @Test("QP: literal trailing whitespace is stripped at hard breaks; =20 is kept")
    func qpTrailingWhitespace() {
        let input = "padded   \r\nintentional=20\r\nend"
        let (data, diags) = TransferEncoding.decodeQuotedPrintable(Data(input.utf8), limit: 1024)
        #expect(String(decoding: data, as: UTF8.self) == "padded\r\nintentional \r\nend")
        #expect(diags.isEmpty)
    }

    @Test("QP: soft breaks with CRLF and bare LF both vanish")
    func qpSoftBreaks() {
        let (crlf, _) = TransferEncoding.decodeQuotedPrintable(Data("ab=\r\ncd".utf8), limit: 1024)
        let (lf, _) = TransferEncoding.decodeQuotedPrintable(Data("ab=\ncd".utf8), limit: 1024)
        #expect(String(decoding: crlf, as: UTF8.self) == "abcd")
        #expect(String(decoding: lf, as: UTF8.self) == "abcd")
    }

    @Test("QP: '=X' truncated at EOF is kept verbatim with diagnostic")
    func qpTruncatedEscapeAtEOF() {
        let (data, diags) = TransferEncoding.decodeQuotedPrintable(Data("ab=4".utf8), limit: 1024)
        #expect(String(decoding: data, as: UTF8.self) == "ab=4")
        #expect(diags.contains { $0.code == "invalid-quoted-printable" })
    }

    // MARK: - size cap (synthetic, never a committed fixture)

    @Test("Identity body larger than the cap is truncated with diagnostic")
    func identityCap() {
        let big = Data(repeating: UInt8(ascii: "A"), count: MIMEParser.Limits.maxDecodedPartBytes + 4096)
        let (data, diags) = TransferEncoding.decode(big, encoding: "8bit")
        #expect(data.count == MIMEParser.Limits.maxDecodedPartBytes)
        #expect(diags.contains { $0.code == "decoded-part-too-large" })
    }

    @Test("Base64 output stops at the cap with diagnostic")
    func base64Cap() {
        // 14MB of zeros base64-encoded (~18.7MB text) must clamp to the cap.
        let big = Data(repeating: 0, count: 14 * 1024 * 1024).base64EncodedData()
        let (data, diags) = TransferEncoding.decode(big, encoding: "base64")
        #expect(data.count == MIMEParser.Limits.maxDecodedPartBytes)
        #expect(diags.contains { $0.code == "decoded-part-too-large" })
    }

    @Test("Unknown transfer encoding passes bytes through with diagnostic")
    func unknownTransferEncoding() {
        let (data, diags) = TransferEncoding.decode(Data("hello".utf8), encoding: "x-uuencode")
        #expect(String(decoding: data, as: UTF8.self) == "hello")
        #expect(diags.contains { $0.code == "unknown-transfer-encoding" })
    }
}
