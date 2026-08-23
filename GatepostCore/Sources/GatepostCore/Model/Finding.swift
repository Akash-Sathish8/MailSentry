import Foundation

/// A single piece of evidence produced by one detector.
///
/// The `evidenceExcerpt` is a short, sanitized window around the span with the
/// hidden content made visible (e.g. zero-width runs rendered as their code
/// points). Alongside `FindingRecord.rawExcerpt` (a capped window of wire
/// bytes), these excerpts are the only message-derived text MailSentry ever
/// persists — full message bodies never are.
public struct Finding: Codable, Equatable, Sendable {
    /// Stable detector identifier, e.g. `"zero-width"`. Matches `Detector.identifier`.
    public var detectorID: String
    public var confidence: Confidence
    public var span: Span
    /// One-line, human-readable description of what fired.
    public var summary: String
    /// Sanitized excerpt around the span, with hidden content made visible.
    public var evidenceExcerpt: String?

    public init(
        detectorID: String,
        confidence: Confidence,
        span: Span,
        summary: String,
        evidenceExcerpt: String? = nil
    ) {
        self.detectorID = detectorID
        self.confidence = confidence
        self.span = span
        self.summary = summary
        self.evidenceExcerpt = evidenceExcerpt
    }
}
