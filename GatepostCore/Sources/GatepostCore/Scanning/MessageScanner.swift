import Foundation

/// The scan pipeline: raw bytes → parsed tree → every registered detector →
/// one `Verdict`. The extension adapter and the fixture corpus runner both go
/// through this type, so what ships is what the tests exercise.
public struct MessageScanner: Sendable {
    /// Single source of truth for what runs in production. Detectors join this
    /// list as their tasks land (3–5 come after the Task 8 review).
    public static var defaultDetectors: [any Detector] {
        [ZeroWidthDetector(), HiddenCSSDetector()]
    }

    public let detectors: [any Detector]

    public init(detectors: [any Detector] = MessageScanner.defaultDetectors) {
        self.detectors = detectors
    }

    public func scan(_ raw: Data) -> Verdict {
        scan(parsed: MIMEParser().parse(raw))
    }

    public func scan(parsed: ParsedMessage) -> Verdict {
        var findings: [Finding] = []
        var benignHiddenSpans: [Span] = []
        for detector in detectors {
            // The HiddenCSS detector also reports the spans of hidden regions it
            // judged benign (preheaders, empty spacers). Combining detectors is
            // the scanner's job, so the one cross-detector reconciliation lives
            // here rather than leaking into either detector.
            if let css = detector as? HiddenCSSDetector {
                let result = css.analyze(parsed)
                findings += result.findings
                benignHiddenSpans += result.benignHiddenSpans
            } else {
                findings += detector.scan(parsed)
            }
        }
        if !benignHiddenSpans.isEmpty {
            findings = findings.filter {
                Self.keep(finding: $0, insideBenign: benignHiddenSpans, parsed: parsed)
            }
        }
        return Verdict(findings: findings, diagnostics: parsed.diagnostics)
    }

    /// A zero-width run sitting entirely inside a benign preheader/spacer is that
    /// region's invisible padding, not a separate attack — drop it. The one
    /// exception is a run that smuggles ASCII through Unicode tag characters: that
    /// is a real payload and must surface no matter where it hides.
    static func keep(finding: Finding, insideBenign spans: [Span], parsed: ParsedMessage) -> Bool {
        guard finding.detectorID == ZeroWidthDetector.identifier else { return true }
        let contained = spans.contains { span in
            span.partPath == finding.span.partPath
                && span.start <= finding.span.start
                && span.end >= finding.span.end
        }
        guard contained else { return true }

        guard let part = parsed.part(atPath: finding.span.partPath),
              let text = part.decodedText else { return false }
        let scalars = Array(text.unicodeScalars)
        let start = max(0, min(finding.span.start, scalars.count))
        let end = max(start, min(finding.span.end, scalars.count))
        return scalars[start..<end].contains { InvisibleCharacters.smuggledASCII(of: $0) != nil }
    }
}
