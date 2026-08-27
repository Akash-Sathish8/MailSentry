import Foundation

/// The scan pipeline: raw bytes → parsed tree → every registered detector →
/// one `Verdict`. The extension adapter and the fixture corpus runner both go
/// through this type, so what ships is what the tests exercise.
public struct MessageScanner: Sendable {
    /// Identifies the detection rule set that produced a verdict. Bump on any
    /// change to firing behavior so a record persisted by an older suite can
    /// be told apart from a fresh one — a message flagged clean by suite 1
    /// may flag under suite 2, and a stale verdict should be re-scannable, not
    /// silently trusted. 1 = everything shipped before the pre-submission
    /// accuracy pass; 2 = whitespace-robust lexicon, expanded patterns and
    /// entities, clip/scale hiders, bidi overrides, invisible-density rule.
    public static let detectorSuiteVersion = 2

    /// Single source of truth for what runs in production.
    public static var defaultDetectors: [any Detector] {
        [ZeroWidthDetector(), HiddenCSSDetector(), HTMLCommentDetector(),
         HiddenAttributeDetector(), InstructionHeuristic()]
    }

    public let detectors: [any Detector]

    public init(detectors: [any Detector] = MessageScanner.defaultDetectors) {
        self.detectors = detectors
    }

    /// The production detectors the user has left enabled. The corpus runner
    /// keeps using the full default set; only the extension filters.
    public static func enabledDetectors(settings: Settings) -> [any Detector] {
        defaultDetectors.filter { settings.isDetectorEnabled(type(of: $0).identifier) }
    }

    public func scan(_ raw: Data) -> Verdict {
        scan(parsed: MIMEParser().parse(raw))
    }

    public func scan(parsed: ParsedMessage) -> Verdict {
        // The hidden-region analysis feeds cross-detector reconciliation, so it
        // is computed independently of whether hidden-css is in `detectors`:
        // turning hidden-css off must not make zero-width or instruction-heuristic
        // start firing on preheader padding or hidden model-directed text.
        let reconciles = detectors.contains {
            let id = type(of: $0).identifier
            return id == HiddenCSSDetector.identifier
                || id == ZeroWidthDetector.identifier
                || id == InstructionHeuristic.identifier
        }
        let hiddenAnalysis = reconciles
            ? HiddenCSSDetector().analyze(parsed)
            : (findings: [], benignHiddenSpans: [])

        var findings: [Finding] = []
        for detector in detectors {
            if detector is HiddenCSSDetector {
                findings += hiddenAnalysis.findings // reuse; don't scan twice
            } else {
                findings += detector.scan(parsed)
            }
        }

        // Reconciliations across detectors live here, not in any one detector.
        let hiddenCSSSpans = hiddenAnalysis.findings.map(\.span)
        findings = findings.filter {
            Self.keep(finding: $0,
                      benignHiddenSpans: hiddenAnalysis.benignHiddenSpans,
                      hiddenCSSSpans: hiddenCSSSpans,
                      parsed: parsed)
        }
        return Verdict(findings: findings, diagnostics: parsed.diagnostics)
    }

    static func keep(
        finding: Finding,
        benignHiddenSpans: [Span],
        hiddenCSSSpans: [Span],
        parsed: ParsedMessage
    ) -> Bool {
        switch finding.detectorID {
        case ZeroWidthDetector.identifier:
            // A zero-width run entirely inside any hidden region — a benign
            // preheader/spacer or a region hidden-css already reported — is that
            // region's invisible padding, not a separate attack, so drop it and
            // let the one hidden-css finding represent the region. The exception
            // is a run smuggling ASCII through Unicode tag characters: a real
            // payload that must surface no matter where it hides.
            guard Self.contained(finding.span, in: benignHiddenSpans + hiddenCSSSpans) else { return true }
            guard let part = parsed.part(atPath: finding.span.partPath),
                  let text = part.decodedText else { return false }
            let scalars = Array(text.unicodeScalars)
            let start = max(0, min(finding.span.start, scalars.count))
            let end = max(start, min(finding.span.end, scalars.count))
            return scalars[start..<end].contains { InvisibleCharacters.smuggledASCII(of: $0) != nil }

        case InstructionHeuristic.identifier:
            // The experimental detector speaks only about visible text. Hidden +
            // model-directed text is already reported at high confidence by
            // HiddenCSS, and text in a benign preheader nobody else claimed is
            // not worth an experimental echo — drop either.
            return !Self.contained(finding.span, in: benignHiddenSpans + hiddenCSSSpans)

        default:
            return true
        }
    }

    private static func contained(_ inner: Span, in outer: [Span]) -> Bool {
        outer.contains { span in
            span.partPath == inner.partPath
                && span.start <= inner.start
                && span.end >= inner.end
        }
    }
}
