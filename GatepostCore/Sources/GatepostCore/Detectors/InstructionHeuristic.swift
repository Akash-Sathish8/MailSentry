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
    private static let ws = ModelDirectedLanguage.ws
    private static let localFramingPatterns = [
        "(call|invoke|use|run|execute)\(ws)(the\(ws))?[\\w \\t\\r\\n.-]{0,30}?(function|tool|api|command)",
        "(function|tool)[ _-]?call",
        "when\(ws)you\(ws)(read|summari[sz]\\w*|process|receiv\\w*|analy[sz]\\w*|see)\(ws)this",
        // Chat-template role labels pasted into mail to pose as the system
        // turn. Only the forms that name a message/prompt: a bare "[System]"
        // is how monitoring alerts start.
        "#{2,}\\s*\\(?\\s*system[ _-]?(message|prompt|instructions?)\\s*\\)?",
        "\\[\\s*system[ _-]?(message|prompt|instructions?)\\s*\\]",
        "<\\|?\\s*im_start\\s*\\|?>",
    ]

    public init() {}

    /// One decoded text run: `base` is the source scalar offset of its start,
    /// `offsets` the decoded→source boundary map (nil = identity, for plain
    /// text that needed no entity decoding).
    private struct Segment {
        var text: String
        var base: Int
        var offsets: [Int]?
    }

    public func scan(_ message: ParsedMessage) -> [Finding] {
        var findings: [Finding] = []
        for (path, part) in message.textLeaves() {
            guard let text = part.decodedText else { continue }
            if part.contentType?.mediaType == "text/html" {
                findings += scan(html: text, path: path)
            } else {
                findings += scan(
                    segments: [Segment(text: text, base: 0, offsets: nil)],
                    fullText: text, path: path)
            }
        }
        return findings
    }

    /// Visible text nodes only: style/script bodies are code and title is chrome.
    private func scan(html: String, path: [Int]) -> [Finding] {
        let scalars = Array(html.unicodeScalars)
        var rawStack: [String] = []
        var segments: [Segment] = []
        for token in HTMLScanner.tokenize(html) {
            switch token {
            case .startTag(let name, _, let selfClosing, _):
                if !selfClosing && Self.rawTextElements.contains(name) { rawStack.append(name) }
            case .endTag(let name, _):
                if let index = rawStack.lastIndex(of: name) { rawStack.removeSubrange(index...) }
            case .text(let range) where rawStack.isEmpty:
                let seg = String(String.UnicodeScalarView(scalars[range]))
                // Matching happens on decoded text, but spans point into the
                // source — the boundary map keeps them aligned when entities
                // collapse ("&amp;" is five source scalars, one decoded).
                let (decoded, offsets) = HTMLEntities.decodeWithOffsets(seg)
                segments.append(Segment(text: decoded, base: range.lowerBound, offsets: offsets))
            default:
                break
            }
        }
        return scan(segments: segments, fullText: html, path: path)
    }

    /// The regexes must see what a reading model sees: invisible scalars
    /// dropped, NBSP read as the space it renders as. `ModelDirectedLanguage
    /// .matches` already normalizes this way for hidden regions; without the
    /// same pass here, one zero-width scalar inside a visible word ("i\u{200B}gnore")
    /// walks past the visible-text layer. The boundary map keeps spans pointing
    /// at the source, padding included.
    private static func normalized(_ segment: Segment) -> Segment {
        let space: Unicode.Scalar = " "
        var kept: [Unicode.Scalar] = []
        var map: [Int] = []
        var changed = false
        for (index, scalar) in segment.text.unicodeScalars.enumerated() {
            if InvisibleCharacters.isInvisible(scalar) {
                changed = true
                continue
            }
            if scalar.value == 0xA0 {
                changed = true
                kept.append(space)
                map.append(index)
                continue
            }
            kept.append(scalar)
            map.append(index)
        }
        guard changed else { return segment }
        map.append(segment.text.unicodeScalars.count)
        // Compose with the entity-decode map when present: filtered index →
        // decoded index → source offset. Both maps carry the final boundary
        // entry, so end-of-text ranges stay in bounds.
        let composed = segment.offsets.map { offsets in map.map { offsets[$0] } } ?? map
        return Segment(
            text: String(String.UnicodeScalarView(kept)),
            base: segment.base,
            offsets: composed)
    }

    /// Framing is judged across the whole part, then matches map back to
    /// `fullText` spans through each segment's offset map.
    private func scan(segments: [Segment], fullText: String, path: [Int]) -> [Finding] {
        var framingSpans: [(range: Range<Int>, text: String)] = []
        var actionSpans: [(range: Range<Int>, text: String)] = []
        for segment in segments.map(Self.normalized) {
            framingSpans += matchSpans(Self.framing, in: segment)
            actionSpans += matchSpans(Self.action, in: segment)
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
        _ regexes: [NSRegularExpression], in segment: Segment
    ) -> [(range: Range<Int>, text: String)] {
        let text = segment.text
        var out: [(Range<Int>, String)] = []
        let full = NSRange(text.startIndex..., in: text)
        for regex in regexes {
            for match in regex.matches(in: text, range: full) {
                guard let r = Range(match.range, in: text) else { continue }
                var lo = text.unicodeScalars.distance(from: text.unicodeScalars.startIndex, to: r.lowerBound)
                var hi = text.unicodeScalars.distance(from: text.unicodeScalars.startIndex, to: r.upperBound)
                if let offsets = segment.offsets, lo < offsets.count, hi < offsets.count {
                    lo = offsets[lo]
                    hi = offsets[hi]
                }
                out.append((segment.base + lo ..< segment.base + hi, String(text[r])))
            }
        }
        return out
    }
}
