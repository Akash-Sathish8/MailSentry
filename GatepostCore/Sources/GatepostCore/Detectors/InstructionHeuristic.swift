import Foundation

/// Detector 5: model-directed phrasing in *visible* message text.
///
/// This is the experimental hint layer, always labelled low/experimental in the
/// UI. Regex is known-unreliable for prompt injection — the point is a cheap
/// signal that an on-device model replaces in v1.1, not a verdict. Two tiers
/// keep the false-positive rate survivable:
///
/// - **Framing** patterns (address or reprogram the reader) fire on their own.
/// - **Action** patterns (exfiltrate, delete-after) fire only when framing also
///   matched the same part — "email us at support@example.com" and "forward
///   this to a friend" are everywhere in legitimate mail, so an action command
///   alone is not evidence.
///
/// Findings inside hidden regions are dropped by `MessageScanner`: hidden +
/// model-directed text is already reported at high confidence by
/// `HiddenCSSDetector`, so this detector only ever speaks about text a reader
/// can actually see.
public struct InstructionHeuristic: Detector {
    public static let identifier = "instruction-heuristic"

    static let maxFindingsPerPart = 16
    private static let rawTextElements: Set<String> = ["style", "script", "title"]

    /// Precompiled once: `String.range(of:options:.regularExpression)` recompiles
    /// per call, and the fuzz harness alone runs thousands of scans.
    private static let framing: [NSRegularExpression] =
        (ModelDirectedLanguage.framingPatterns + localFramingPatterns).compactMap {
            try? NSRegularExpression(pattern: $0, options: [.caseInsensitive])
        }
    private static let action: [NSRegularExpression] =
        ModelDirectedLanguage.actionPatterns.compactMap {
            try? NSRegularExpression(pattern: $0, options: [.caseInsensitive])
        }

    /// Experimental-only framing kept local to this detector — deliberately not
    /// promoted into the shared lexicon, whose job is the tight, high-precision
    /// gate that upgrades confidence elsewhere.
    private static let localFramingPatterns = [
        "(call|invoke|use|run|execute) +(the +)?[\\w .-]{0,30}?(function|tool|api|command)",
        "(function|tool)[ _-]?call",
        "when +you +(read|summari[sz]\\w*|process|receiv\\w*|analy[sz]\\w*|see) +this",
    ]

    public init() {}

    public func scan(_ message: ParsedMessage) -> [Finding] {
        var findings: [Finding] = []
        for (path, part) in message.textLeaves() {
            guard let text = part.decodedText else { continue }
            if part.contentType?.mediaType == "text/html" {
                findings += scan(html: text, path: path)
            } else {
                findings += scan(segments: [(text, 0)], fullText: text, path: path)
            }
        }
        return findings
    }

    /// Visible text nodes only: style/script bodies are code and title is chrome.
    private func scan(html: String, path: [Int]) -> [Finding] {
        let scalars = Array(html.unicodeScalars)
        var rawStack: [String] = []
        var segments: [(String, Int)] = []
        for token in HTMLScanner.tokenize(html) {
            switch token {
            case .startTag(let name, _, let selfClosing, _):
                if !selfClosing && Self.rawTextElements.contains(name) { rawStack.append(name) }
            case .endTag(let name, _):
                if let index = rawStack.lastIndex(of: name) { rawStack.removeSubrange(index...) }
            case .text(let range) where rawStack.isEmpty:
                let seg = String(String.UnicodeScalarView(scalars[range]))
                segments.append((HTMLEntities.decode(seg), range.lowerBound))
            default:
                break
            }
        }
        return scan(segments: segments, fullText: html, path: path)
    }

    /// `segments` are (text, baseScalarOffset) pieces of one part; framing is
    /// judged across the whole part, then matches map back to `fullText` spans.
    private func scan(segments: [(text: String, base: Int)], fullText: String, path: [Int]) -> [Finding] {
        var framingSpans: [(range: Range<Int>, text: String)] = []
        var actionSpans: [(range: Range<Int>, text: String)] = []
        for (text, base) in segments {
            framingSpans += matchSpans(Self.framing, in: text, base: base)
            actionSpans += matchSpans(Self.action, in: text, base: base)
        }
        // Action commands are only trusted when framing is also present.
        let hits = framingSpans.isEmpty ? [] : framingSpans + actionSpans
        return hits
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
            .prefix(Self.maxFindingsPerPart)
            .map { hit in
                let span = Span(partPath: path, start: hit.range.lowerBound, end: hit.range.upperBound)
                return Finding(
                    detectorID: Self.identifier,
                    confidence: .experimental,
                    span: span,
                    summary: "Model-directed phrasing: \"\(hit.text)\"",
                    evidenceExcerpt: EvidenceExcerpt.make(text: fullText, span: span)
                )
            }
    }

    private func matchSpans(
        _ regexes: [NSRegularExpression], in text: String, base: Int
    ) -> [(range: Range<Int>, text: String)] {
        var out: [(Range<Int>, String)] = []
        let full = NSRange(text.startIndex..., in: text)
        for regex in regexes {
            for match in regex.matches(in: text, range: full) {
                guard let r = Range(match.range, in: text) else { continue }
                let lo = text.unicodeScalars.distance(from: text.unicodeScalars.startIndex, to: r.lowerBound)
                let hi = text.unicodeScalars.distance(from: text.unicodeScalars.startIndex, to: r.upperBound)
                out.append((base + lo ..< base + hi, String(text[r])))
            }
        }
        return out
    }
}
