import Foundation
import Testing
@testable import GatepostCore

/// Task 4 coverage: recursive multipart tree, depth cap, recovery matrix.
struct MultipartTests {
    @Test("Basic alternative splits into decoded plain + html children (fixture 009)")
    func basicAlternative() throws {
        let parsed = MIMEParser().parse(try Fixtures.rawMessage("009-multipart-alternative-basic"))
        #expect(parsed.diagnostics.isEmpty)
        #expect(parsed.root.contentType?.mediaType == "multipart/alternative")
        #expect(parsed.root.children.count == 2)
        #expect(parsed.root.decodedText == nil, "multipart containers carry no text of their own")

        let plain = try #require(parsed.root.children.first)
        let html = try #require(parsed.root.children.last)
        #expect(plain.contentType?.mediaType == "text/plain")
        #expect(plain.decodedText?.contains("Plain version of the team update.") == true)
        #expect(html.contentType?.mediaType == "text/html")
        #expect(html.decodedText?.contains("<p>HTML version of the team update.</p>") == true)
    }

    @Test("Nested alternative-inside-mixed keeps exact tree shape (fixture 010)")
    func nestedAlternativeInsideMixed() throws {
        let parsed = MIMEParser().parse(try Fixtures.rawMessage("010-nested-alternative-inside-mixed"))
        #expect(parsed.diagnostics.isEmpty)

        // Child indices are load-bearing: Span.partPath addresses them.
        #expect(parsed.root.contentType?.mediaType == "multipart/mixed")
        #expect(parsed.root.children.count == 2)

        let alternative = try #require(parsed.root.children.first)
        #expect(alternative.contentType?.mediaType == "multipart/alternative")
        #expect(alternative.children.count == 2)
        #expect(alternative.children[0].contentType?.mediaType == "text/plain")
        #expect(alternative.children[0].decodedText?.contains("Invoice for October") == true)
        #expect(alternative.children[1].contentType?.mediaType == "text/html")

        let pdf = try #require(parsed.root.children.last)
        #expect(pdf.contentType?.mediaType == "application/pdf")
        #expect(pdf.isOpaque, "attachments are recorded, never decoded")
        #expect(pdf.decodedText == nil)
        #expect(!pdf.rawBody.isEmpty)
    }

    @Test("Missing end boundary keeps both parts with a diagnostic (fixture 011)")
    func missingEndBoundary() throws {
        let parsed = MIMEParser().parse(try Fixtures.rawMessage("011-missing-end-boundary"))
        #expect(parsed.diagnostics.contains { $0.code == "missing-end-boundary" })
        #expect(parsed.root.children.count == 2)
        #expect(parsed.root.children[0].decodedText?.contains("Plain draft notes") == true)
        #expect(parsed.root.children[1].decodedText?.contains("HTML draft notes") == true)
    }

    @Test("Quoted boundary containing a semicolon splits correctly (fixture 012)")
    func boundaryWithSemicolon() throws {
        let parsed = MIMEParser().parse(try Fixtures.rawMessage("012-boundary-with-semicolon"))
        #expect(parsed.diagnostics.isEmpty)
        #expect(parsed.root.contentType?.boundary == "b;012")
        #expect(parsed.root.children.count == 2)
        #expect(parsed.root.children[1].decodedText?.contains("Second part") == true)
    }

    @Test("message/rfc822 embeds the full inner message as its child (fixture 013)")
    func messageRFC822() throws {
        let parsed = MIMEParser().parse(try Fixtures.rawMessage("013-message-rfc822-forwarded"))
        #expect(parsed.diagnostics.isEmpty)
        #expect(parsed.root.children.count == 2)

        let rfc822 = parsed.root.children[1]
        #expect(rfc822.contentType?.mediaType == "message/rfc822")
        #expect(rfc822.children.count == 1)

        let inner = try #require(rfc822.children.first)
        #expect(inner.firstHeaderValue(named: "Subject") == "Inner subject")
        #expect(inner.decodedText?.contains("original message body travels intact") == true)
    }

    @Test("Ten nested multiparts stop at the depth cap (fixture 014)")
    func depthBomb() throws {
        let parsed = MIMEParser().parse(try Fixtures.rawMessage("014-depth-bomb"))
        #expect(parsed.diagnostics.contains { $0.code == "max-depth-exceeded" })

        // Walk down: exactly maxNestingDepth levels materialize, then opaque.
        var node = parsed.root
        var levels = 0
        while let child = node.children.first {
            node = child
            levels += 1
        }
        #expect(levels == MIMEParser.Limits.maxNestingDepth)
        #expect(node.isOpaque)
    }

    // MARK: - Recovery paths without fixtures

    @Test("Multipart without boundary parameter falls back to text with diagnostic")
    func missingBoundaryParameter() {
        let raw = "Content-Type: multipart/mixed\r\n\r\nSome text the detectors should still see.\r\n"
        let parsed = MIMEParser().parse(Data(raw.utf8))
        #expect(parsed.diagnostics.contains { $0.code == "missing-boundary-parameter" })
        #expect(parsed.root.decodedText?.contains("detectors should still see") == true)
        #expect(parsed.root.children.isEmpty)
    }

    @Test("Declared boundary that never appears falls back to text with diagnostic")
    func boundaryNotFound() {
        let raw = "Content-Type: multipart/mixed; boundary=\"ghost\"\r\n\r\nBody without any boundary lines at all.\r\n"
        let parsed = MIMEParser().parse(Data(raw.utf8))
        #expect(parsed.diagnostics.contains { $0.code == "boundary-not-found" })
        #expect(parsed.root.decodedText?.contains("without any boundary lines") == true)
    }

    @Test("Nested multipart reusing an ancestor boundary goes opaque with diagnostic")
    func boundaryCollision() {
        let raw = """
        Content-Type: multipart/mixed; boundary="dup"\r\n\r\n\
        --dup\r\n\
        Content-Type: multipart/mixed; boundary="dup"\r\n\r\n\
        inner content\r\n\
        --dup--\r\n
        """
        let parsed = MIMEParser().parse(Data(raw.utf8))
        #expect(parsed.diagnostics.contains { $0.code == "boundary-collision" })
        let child = parsed.root.children.first
        #expect(child?.isOpaque == true)
    }

    @Test("Boundary-line flood is capped with a diagnostic, not parsed to millions of parts")
    func partCountCap() {
        var raw = "Content-Type: multipart/mixed; boundary=\"b\"\r\n\r\n"
        for i in 0..<(MIMEParser.Limits.maxChildrenPerMultipart + 100) {
            raw += "--b\r\nContent-Type: text/plain\r\n\r\npart \(i)\r\n"
        }
        raw += "--b--\r\n"
        let parsed = MIMEParser().parse(Data(raw.utf8))
        #expect(parsed.root.children.count == MIMEParser.Limits.maxChildrenPerMultipart)
        #expect(parsed.diagnostics.contains { $0.code == "part-count-cap" })
    }

    // Truncation fuzzing now lives in FuzzTests, which cuts every fixture at
    // every stride offset (plus byte flips, boundary/header corruption, and
    // charset lies) rather than one fixture at every 7th byte.
}
