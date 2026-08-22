import Foundation

/// The scan pipeline: raw bytes → parsed tree → every registered detector →
/// one `Verdict`. The extension adapter and the fixture corpus runner both go
/// through this type, so what ships is what the tests exercise.
public struct MessageScanner: Sendable {
    /// Single source of truth for what runs in production. Detectors join this
    /// list as their tasks land (hidden-css in Task 6).
    public static var defaultDetectors: [any Detector] {
        [ZeroWidthDetector()]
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
        for detector in detectors {
            findings += detector.scan(parsed)
        }
        return Verdict(findings: findings, diagnostics: parsed.diagnostics)
    }
}
