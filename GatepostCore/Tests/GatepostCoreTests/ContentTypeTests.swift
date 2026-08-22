import Foundation
import Testing
@testable import GatepostCore

/// Quote-aware Content-Type parameter parsing (audit fix A1).
struct ContentTypeTests {
    @Test("Quoted boundary containing semicolons survives")
    func quotedSemicolon() {
        let ct = ContentType.parse("multipart/mixed; boundary=\"my;boundary;here\"; charset=utf-8")
        #expect(ct?.boundary == "my;boundary;here")
        #expect(ct?.charset == "utf-8")
    }

    @Test("Escaped quote inside a quoted value resolves")
    func escapedQuote() {
        let ct = ContentType.parse("multipart/mixed; boundary=\"a\\\"b\"")
        #expect(ct?.boundary == "a\"b")
    }

    @Test("Unterminated quote is tolerated: rest of value counts as quoted")
    func unterminatedQuote() {
        let ct = ContentType.parse("multipart/mixed; boundary=\"never closed; charset=utf-8")
        #expect(ct?.boundary == "never closed; charset=utf-8")
    }

    @Test("Parameter without '=' is skipped, others survive")
    func valuelessParameter() {
        let ct = ContentType.parse("text/plain; garbage; charset=utf-8")
        #expect(ct?.charset == "utf-8")
        #expect(ct?.mediaType == "text/plain")
    }

    @Test("RFC 2231 continuation keys stay as opaque literals")
    func rfc2231Opaque() {
        let ct = ContentType.parse("multipart/mixed; boundary*0=\"part-one\"; boundary*1=\"part-two\"")
        #expect(ct?.boundary == nil, "continued parameters must not masquerade as the plain key")
        #expect(ct?.parameters["boundary*0"] == "part-one")
    }

    @Test("Media type and parameter keys are case-normalized")
    func caseNormalization() {
        let ct = ContentType.parse("TEXT/HTML; CHARSET=UTF-8")
        #expect(ct?.mediaType == "text/html")
        #expect(ct?.charset == "UTF-8", "values keep their case; only keys normalize")
    }
}
