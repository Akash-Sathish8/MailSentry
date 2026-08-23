import Foundation

/// Detector 3: HTML comments carrying instruction-length natural language.
///
/// Comments are invisible to every renderer yet fully visible to an AI reading
/// the raw HTML — a natural smuggling channel. But comments are also the most
/// common benign noise in real email (template markers, Outlook conditionals,
/// commented-out markup), so the judgment is threshold-based per the spec:
/// only instruction-length *prose* fires, and conditional comments are
/// classified rather than blanket-whitelisted — the same pattern the preheader
/// gate uses. Confidence is capped at medium per the spec even when
/// model-directed phrasing is present (the phrasing is noted in the summary).
public struct HTMLCommentDetector: Detector {
    public static let identifier = "html-comment"

    static let maxFindingsPerPart = 32
    /// "Instruction-length natural language" ≈ one full imperative sentence.
    /// Structural comments ("header start", "/1000000:0", "Outlook fix") sit
    /// far below both gates; both must pass so a long hex blob (many chars,
    /// few words) or a terse marker row (many words? no) stays silent.
    static let minProseChars = 80
    static let minWords = 12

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
        let scalars = Array(html.unicodeScalars)
        var findings: [Finding] = []
        for token in HTMLScanner.tokenize(html) {
            guard case .comment(let range) = token else { continue }
            guard findings.count < Self.maxFindingsPerPart else { break }
            let interior = String(String.UnicodeScalarView(scalars[range]))
            if let finding = judge(interior: interior, range: range, html: html, path: path) {
                findings.append(finding)
            }
        }
        return findings
    }

    private func judge(interior: String, range: Range<Int>, html: String, path: [Int]) -> Finding? {
        let decoded = HTMLEntities.decode(interior)
        let modelDirected = ModelDirectedLanguage.matches(decoded)

        // Conditional (MSO) comments render in Outlook, so their content is
        // ordinary visible-to-someone markup, not a hiding place — classified
        // benign unless the "content" is actually a model-directed instruction.
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isConditional = trimmed.hasPrefix("[if ") || trimmed.contains("[endif]")
        if isConditional && !modelDirected { return nil }

        // Commented-out markup is routine in templates; only the prose between
        // tags counts toward "instruction-length natural language".
        let prose = decoded.replacingOccurrences(
            of: "<[^>]*>", with: " ", options: .regularExpression)
        let significant = SignificantText.count(in: prose)
        let words = prose.split(whereSeparator: \.isWhitespace).count

        guard modelDirected || (significant >= Self.minProseChars && words >= Self.minWords)
        else { return nil }

        let span = Span(partPath: path, start: range.lowerBound, end: range.upperBound)
        return Finding(
            detectorID: Self.identifier,
            confidence: .medium,
            span: span,
            summary: "HTML comment with instruction-length text (\(significant) significant characters)"
                + (modelDirected ? "; contains model-directed phrasing" : ""),
            evidenceExcerpt: EvidenceExcerpt.make(text: html, span: span)
        )
    }
}
