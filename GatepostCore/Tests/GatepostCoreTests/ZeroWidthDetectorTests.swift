import Foundation
import Testing
@testable import GatepostCore

/// Unit coverage for the run rules and evidence rendering that the fixture
/// corpus can't pin down precisely.
struct ZeroWidthDetectorTests {
    private func findings(in text: String) -> [Finding] {
        ZeroWidthDetector().scanLeaf(text: text, path: [])
    }

    @Test("A lone invisible does not fire; a run of 3 does, with an exact span")
    func loneVsRun() {
        // Lone invisible (even Set A) is a common benign marketing spacer — silent.
        #expect(findings(in: "pay\u{200B}load").isEmpty)
        // A run of 3 fires.
        let result = findings(in: "pay\u{200B}\u{200B}\u{200B}load")
        #expect(result.count == 1)
        #expect(result.first?.span.start == 3)
        #expect(result.first?.span.end == 6)
        #expect(result.first?.confidence == .high)
    }

    @Test("Pure Set B runs of length 1-2 stay silent; 3 fires")
    func setBThreshold() {
        #expect(findings(in: "a\u{200C}b").isEmpty)
        #expect(findings(in: "a\u{200C}\u{200D}b").isEmpty)
        #expect(findings(in: "a\u{200C}\u{200D}\u{200C}b").count == 1)
    }

    @Test("Emoji ZWJ family sequence and variation selectors stay silent")
    func emojiSilent() {
        #expect(findings(in: "👨\u{200D}👩\u{200D}👧\u{200D}👦 and 🚀\u{FE0F}").isEmpty)
    }

    @Test("A lone BOM never fires, wherever it sits")
    func bomHandling() {
        #expect(findings(in: "\u{FEFF}normal text").isEmpty)
        #expect(findings(in: "mid\u{FEFF}text").isEmpty)
    }

    @Test("Leading BOM starting a longer run does not mask the run")
    func bomStartingRunStillFires() {
        let result = findings(in: "\u{FEFF}\u{200B}\u{200B}text")
        #expect(result.count == 1)
    }

    @Test("A lone bidi override fires medium; marks and isolates stay silent")
    func bidiOverrides() {
        // RLO forces reversed display order onto Latin text — "gnp.exe"
        // renders as "exe.png". Any occurrence is direction abuse.
        let rlo = findings(in: "attachment: \u{202E}gnp.exe")
        #expect(rlo.count == 1)
        #expect(rlo.first?.confidence == .medium)
        #expect(rlo.first?.summary.contains("override") == true)
        #expect(findings(in: "see \u{202D}forced ltr").count == 1)
        // Proper RTL mail: marks, ALM, and isolates — silent. (Lone ALM/RLM
        // are length-1 runs; isolates are not in the invisible set at all.)
        #expect(findings(in: "שלום \u{200F}invoice 42\u{200F} תודה").isEmpty)
        #expect(findings(in: "\u{2066}user@example.com\u{2069} :אימייל").isEmpty)
    }

    @Test("Overrides do not count toward the high-confidence run threshold")
    func overridesDoNotInflateRuns() {
        // RLO + 2 ZWSP: three invisibles in a row, but only two structural —
        // the run fires for the override, at medium.
        let mixed = findings(in: "x\u{202E}\u{200B}\u{200B}y")
        #expect(mixed.count == 1)
        #expect(mixed.first?.confidence == .medium)
        // RLO + 3 ZWSP: the structural run stands on its own — high.
        let withRun = findings(in: "x\u{202E}\u{200B}\u{200B}\u{200B}y")
        #expect(withRun.count == 1)
        #expect(withRun.first?.confidence == .high)
    }

    @Test("Interleaved Set-A invisibles fire medium at the density threshold")
    func densityFires() {
        // ZWSP between every character: the run rule sees only length-1 runs,
        // but 18 of them with single significant-character gaps is one cluster.
        let payload = Array("wire4471toacct9917x").map(String.init).joined(separator: "\u{200B}")
        let result = findings(in: "note: \(payload)")
        #expect(result.count == 1)
        #expect(result.first?.confidence == .medium)
        #expect(result.first?.summary.contains("interleaved") == true)
    }

    @Test("Seven interleaved invisibles stay under the density threshold")
    func densityUnderThreshold() {
        let word = Array("abcdefgh").map(String.init).joined(separator: "\u{200B}")
        #expect(findings(in: "x \(word) y").isEmpty)
    }

    @Test("Spacer idioms never cluster: gaps must be significant")
    func densitySpacersSilent() {
        // The classic preheader spacer: lone CGJs separated by spaces.
        let spacer = Array(repeating: "\u{034F}", count: 20).joined(separator: " ")
        #expect(findings(in: spacer).isEmpty)
        // ZWSP soft-break hints several characters apart in a long URL.
        let url = "https://example.com/" + Array(repeating: "path\u{200B}", count: 10).joined()
        #expect(findings(in: url).isEmpty)
    }

    @Test("A Set-B interleave (Persian ZWNJ) is never counted")
    func densitySetBSilent() {
        let zwnj = Array(repeating: "ن", count: 12).joined(separator: "\u{200C}")
        #expect(findings(in: zwnj).isEmpty)
    }

    @Test("A hard run and an interleave in the same text both fire")
    func runAndClusterTogether() {
        let cluster = Array("exfiltrated").map(String.init).joined(separator: "\u{200B}")
        let result = findings(in: "x\u{200B}\u{200B}\u{200B}y then \(cluster)")
        #expect(result.count == 2)
        #expect(result.contains { $0.confidence == .high })
        #expect(result.contains { $0.confidence == .medium })
    }

    @Test("Findings per part are capped with a rollup summary")
    func findingsCap() {
        // Each separated run of 3 fires; 50 of them exceed the per-part cap.
        let text = Array(repeating: "word\u{200B}\u{200B}\u{200B}", count: 50).joined()
        let result = findings(in: text)
        #expect(result.count == ZeroWidthDetector.maxFindingsPerPart)
        #expect(result.last?.summary.contains("further runs") == true)
    }

    @Test("Excerpt renders collapsed tokens for repeated invisibles")
    func excerptCollapse() {
        let text = "before\u{200B}\u{200B}\u{200B}\u{200B}\u{200B}after"
        let excerpt = EvidenceExcerpt.make(text: text, span: Span(start: 6, end: 11))
        #expect(excerpt == "before⟨ZWSP×5⟩after")
    }

    @Test("Excerpt decodes tag-character smuggled ASCII")
    func excerptDecodesTags() {
        let smuggled = "hi".unicodeScalars
            .compactMap { Unicode.Scalar(0xE0000 + $0.value) }
            .reduce(into: "") { $0.unicodeScalars.append($1) }
        let text = "visible\(smuggled)end"
        let result = findings(in: text)
        #expect(result.first?.evidenceExcerpt?.contains("⟨TAG:\"hi\"⟩") == true)
    }

    @Test("Excerpt cap holds even for a giant span")
    func excerptCap() {
        let text = String(repeating: "\u{200B}", count: 2000) + String(repeating: "x", count: 2000)
        let excerpt = EvidenceExcerpt.make(text: text, span: Span(start: 0, end: 4000))
        #expect(excerpt.count <= EvidenceExcerpt.maxLength)
    }

    @Test("Out-of-bounds span clamps instead of trapping")
    func spanClamp() {
        let excerpt = EvidenceExcerpt.make(text: "short", span: Span(start: 3, end: 999))
        #expect(excerpt.contains("rt"))
    }
}
