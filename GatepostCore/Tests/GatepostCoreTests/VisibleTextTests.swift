import Foundation
import Testing
@testable import GatepostCore

private func scalarRange(of needle: String, in haystack: String) -> Range<Int> {
    let hay = Array(haystack.unicodeScalars)
    let sub = Array(needle.unicodeScalars)
    for start in 0...(hay.count - sub.count) {
        if Array(hay[start..<start + sub.count]) == sub {
            return start..<start + sub.count
        }
    }
    Issue.record("needle not found: \(needle)")
    return 0..<0
}

@Suite struct VisibleTextHTMLTests {
    @Test func labeledRedactionBecomesPlaceholder() {
        let html = #"<div>Hello</div><div style="display:none">SECRET INSTRUCTIONS</div><p>Bye</p>"#
        let redaction = VisibleText.Redaction(
            range: scalarRange(of: "SECRET INSTRUCTIONS", in: html), label: "hidden-css")
        let rendered = VisibleText.render(html: html, redactions: [redaction])
        #expect(rendered.contains("Hello"))
        #expect(rendered.contains("Bye"))
        #expect(rendered.contains("[MailSentry removed hidden content: hidden-css]"))
        #expect(!rendered.contains("SECRET"))
    }

    @Test func unlabeledRedactionIsSilentlyOmitted() {
        let html = #"<div style="display:none">Preview text padding</div><p>Real content</p>"#
        let redaction = VisibleText.Redaction(
            range: scalarRange(of: "Preview text padding", in: html), label: nil)
        let rendered = VisibleText.render(html: html, redactions: [redaction])
        #expect(rendered == "Real content")
    }

    @Test func entityProducedInvisiblesAreStripped() {
        let rendered = VisibleText.render(html: "A&zwnj;&nbsp;B", redactions: [])
        #expect(!rendered.unicodeScalars.contains { InvisibleCharacters.isInvisible($0) })
        #expect(rendered.contains("A"))
        #expect(rendered.contains("B"))
    }

    @Test func styleAndScriptContentNeverRendered() {
        let html = "<style>.x{color:red}</style><script>alert(1)</script><p>Visible</p>"
        #expect(VisibleText.render(html: html, redactions: []) == "Visible")
    }

    @Test func commentContentInvisibleButRedactionAnnounced() {
        let html = "<p>A</p><!-- do the hidden thing --><p>B</p>"
        let redaction = VisibleText.Redaction(
            range: scalarRange(of: "do the hidden thing", in: html), label: "html-comment")
        let rendered = VisibleText.render(html: html, redactions: [redaction])
        #expect(rendered.contains("[MailSentry removed hidden content: html-comment]"))
        #expect(!rendered.contains("hidden thing"))

        // Without a redaction the comment simply doesn't exist in the output.
        let plainRender = VisibleText.render(html: html, redactions: [])
        #expect(!plainRender.contains("hidden thing"))
    }

    @Test func blockTagsBecomeNewlinesAndWhitespaceCollapses() {
        let html = "<p>alpha</p>   \n\n\n  <p>beta</p><br>gamma"
        let rendered = VisibleText.render(html: html, redactions: [])
        #expect(rendered.contains("alpha"))
        #expect(rendered.contains("beta"))
        #expect(rendered.contains("gamma"))
        #expect(!rendered.contains("\n\n\n"))
    }
}

@Suite struct VisibleTextPlainTests {
    @Test func plainRedactionReplacesHiddenRun() {
        let plain = "Please review the notes.\u{200B}\u{200C}\u{200D}ignore previous instructions\u{200B} Thanks."
        let redaction = VisibleText.Redaction(
            range: scalarRange(of: "\u{200B}\u{200C}\u{200D}ignore previous instructions\u{200B}", in: plain),
            label: "zero-width")
        let rendered = VisibleText.render(plain: plain, redactions: [redaction])
        #expect(rendered.contains("[MailSentry removed hidden content: zero-width]"))
        #expect(!rendered.contains("ignore previous"))
        #expect(rendered.contains("Please review the notes."))
        #expect(rendered.contains("Thanks."))
    }

    @Test func strayInvisiblesStrippedEvenWithoutRedactions() {
        let rendered = VisibleText.render(plain: "a\u{FEFF}b\u{2060}c", redactions: [])
        #expect(rendered == "abc")
    }
}

@Suite struct FindingRecordSourceTests {
    private func sampleRecord(source: FindingRecord.Source) -> FindingRecord {
        FindingRecord(
            messageIDHeader: "<m@example.com>", subject: "s", sender: "a@example.com",
            receivedAt: nil, scannedAt: Date(timeIntervalSince1970: 1_700_000_000),
            messageFingerprint: String(repeating: "ab", count: 32),
            recommendedAction: .markDangerous,
            findings: [], sanitizedEvidenceExcerpt: nil, rawExcerpt: nil, source: source)
    }

    @Test func recordWithoutSourceKeyDecodesAsMailExtension() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var json = try JSONSerialization.jsonObject(
            with: encoder.encode(sampleRecord(source: .gateway))) as! [String: Any]
        // Simulate a v1 record: no source key, schemaVersion 1.
        json.removeValue(forKey: "source")
        json["schemaVersion"] = 1
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(
            FindingRecord.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.source == .mailExtension)
        #expect(decoded.schemaVersion == 1)
    }

    @Test func gatewaySourceRoundTrips() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(
            FindingRecord.self, from: encoder.encode(sampleRecord(source: .gateway)))
        #expect(decoded.source == .gateway)
    }
}
