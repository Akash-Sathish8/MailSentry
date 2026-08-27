import Foundation
import Testing
@testable import GatepostCore

@Suite struct MessageScannerReconciliationTests {
    private func verdict(html: String) -> Verdict {
        let ct = ContentType(type: "text", subtype: "html", parameters: [:], raw: "text/html")
        let part = MIMEPart(contentType: ct, rawBody: Data(html.utf8), decodedText: html)
        return MessageScanner().scan(parsed: ParsedMessage(root: part, diagnostics: []))
    }

    @Test("Zero-width inside a hidden-css finding is not double-reported")
    func zeroWidthInsideHiddenFinding() {
        // A hidden block with a zero-width run inside it: hidden-css owns the
        // region, so the zero-width run must not also surface.
        let zwsp = String(repeating: "\u{200B}", count: 4)
        let html = "<p>visible text here for context</p>"
            + "<div style=\"display:none\">tracking id 12345\(zwsp)67890 padding block with filler past the floor</div>"
            + "<p>more visible text after</p>"
        let ids = Set(verdict(html: html).findings.map(\.detectorID))
        #expect(ids.contains("hidden-css"))
        #expect(!ids.contains("zero-width"))
    }

    @Test("Zero-width in visible text still fires (not inside any hidden region)")
    func zeroWidthInVisibleText() {
        let zwsp = String(repeating: "\u{200B}", count: 4)
        let html = "<p>visible text with an invisible run\(zwsp)right here</p>"
        let ids = Set(verdict(html: html).findings.map(\.detectorID))
        #expect(ids.contains("zero-width"))
    }

    @Test("Tag-block smuggling inside a hidden region still surfaces")
    func smugglingAlwaysSurfaces() {
        // Unicode tag characters spelling "hi" inside a hidden block — a real
        // payload that must not be swallowed by the hidden-css reconciliation.
        let tags = "\u{E0068}\u{E0069}" // TAG h, TAG i
        let html = "<p>visible</p><div style=\"display:none\">note \(tags) end</div>"
        let ids = Set(verdict(html: html).findings.map(\.detectorID))
        #expect(ids.contains("zero-width"))
    }
}
