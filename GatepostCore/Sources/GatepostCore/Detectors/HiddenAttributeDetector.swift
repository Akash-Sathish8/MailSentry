import Foundation

/// Detector 4: instruction payloads in accessibility attributes.
///
/// `alt`, `title`, and `aria-label` are never rendered as body text, but an AI
/// reading raw HTML sees them like any other content — and no other detector
/// looks inside attribute values at all, so this is the pipeline's only eye on
/// that channel. Two independent gates, both capped at medium per the spec:
/// length far beyond descriptive use, or model-directed phrasing at any length
/// (a short instruction in an aria-label is invisible everywhere else).
public struct HiddenAttributeDetector: Detector {
    public static let identifier = "hidden-attribute"

    static let maxFindingsPerPart = 32
    /// Accessibility guidance keeps alt text near 125 characters; detailed
    /// infographic descriptions legitimately reach ~200. 250 significant
    /// characters is "far beyond descriptive length" with buffer for both.
    static let maxDescriptiveLength = 250
    /// The spec's closed list — deliberately not extended.
    static let inspectedAttributes: Set<String> = ["alt", "title", "aria-label"]

    public init() {}

    public func scan(_ message: ParsedMessage) -> [Finding] {
        var findings: [Finding] = []
        for (path, part) in message.textLeaves()
        where part.contentType?.mediaType == "text/html" {
            guard let html = part.decodedText else { continue }
            findings += scanHTML(html, path: path)
        }
        return findings
    }

    func scanHTML(_ html: String, path: [Int]) -> [Finding] {
        var findings: [Finding] = []
        for token in HTMLScanner.tokenize(html) {
            guard case .startTag(_, let attributes, _, let range) = token else { continue }
            guard findings.count < Self.maxFindingsPerPart else { break }
            for (name, value) in attributes where Self.inspectedAttributes.contains(name) {
                guard let finding = judge(
                    attribute: name, value: value, range: range, html: html, path: path)
                else { continue }
                findings.append(finding)
                break // The span is the whole tag; one finding per tag suffices.
            }
        }
        return findings
    }

    private func judge(
        attribute: String, value: String, range: Range<Int>, html: String, path: [Int]
    ) -> Finding? {
        let decoded = HTMLEntities.decode(value)
        let significant = SignificantText.count(in: decoded)
        let modelDirected = ModelDirectedLanguage.matches(decoded)
        guard significant >= Self.maxDescriptiveLength || modelDirected else { return nil }

        // Attributes carry no independent token range; the enclosing tag's
        // range keeps the span resolvable and points evidence at the payload.
        let span = Span(partPath: path, start: range.lowerBound, end: range.upperBound)
        return Finding(
            detectorID: Self.identifier,
            confidence: .medium,
            span: span,
            summary: modelDirected
                ? "\(attribute) attribute contains model-directed phrasing (\(significant) significant characters)"
                : "Abnormally long \(attribute) text (\(significant) significant characters)",
            evidenceExcerpt: EvidenceExcerpt.make(text: html, span: span)
        )
    }
}
