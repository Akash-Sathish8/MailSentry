import Foundation

/// Renders untrusted message content as the text a human would actually see.
/// This is the gateway's sanitization primitive: redacted regions become a
/// visible placeholder (or are silently omitted for benign preheaders), and
/// invisible scalars that survive — including ones *produced* by entity
/// decoding like `&zwnj;` — are stripped outright.
public enum VisibleText {
    public struct Redaction: Sendable, Equatable {
        /// Half-open Unicode-scalar offsets into the source string (the same
        /// convention as `Span`).
        public var range: Range<Int>
        /// Placeholder label, normally a detector id. nil = omit silently
        /// (benign hidden regions a human reader never sees either).
        public var label: String?

        public init(range: Range<Int>, label: String?) {
            self.range = range
            self.label = label
        }
    }

    /// The instruction heuristic removes *visible* text, so its placeholder
    /// must not say "hidden": an assistant repeats the wording to the user
    /// (Evaluation C, run 2 pilot).
    public static func placeholder(for label: String) -> String {
        label == InstructionHeuristic.identifier
            ? "[MailSentry removed text addressed to an AI assistant: \(label)]"
            : "[MailSentry removed hidden content: \(label)]"
    }

    /// HTML → visible text: style/script/head/title content and comments are
    /// never emitted, block-level tags become newlines, entities are decoded.
    /// Labeled redactions announce themselves exactly once even when hidden
    /// inside a skipped container or a comment.
    public static func render(html: String, redactions: [Redaction]) -> String {
        let scalars = Array(html.unicodeScalars)
        let ordered = redactions.enumerated().sorted {
            $0.element.range.lowerBound < $1.element.range.lowerBound
        }
        var emitted = Set<Int>()
        var out = ""
        var skipUntil: String?

        let blockTags: Set<String> = [
            "p", "div", "li", "tr", "table", "ul", "ol", "h1", "h2", "h3", "h4",
            "h5", "h6", "blockquote", "section", "article", "header", "footer",
        ]
        let rawSkip: Set<String> = ["style", "script", "head", "title"]

        for token in HTMLScanner.tokenize(html) {
            switch token {
            case .startTag(let name, _, let selfClosing, _):
                guard skipUntil == nil else { continue }
                let lower = name.lowercased()
                if rawSkip.contains(lower), !selfClosing {
                    skipUntil = lower
                } else if lower == "br" || blockTags.contains(lower) {
                    out.append("\n")
                }
            case .endTag(let name, _):
                let lower = name.lowercased()
                if skipUntil == lower {
                    skipUntil = nil
                } else if skipUntil == nil, blockTags.contains(lower) {
                    out.append("\n")
                }
            case .text(let range):
                emitSegment(
                    scalars, range, ordered, &emitted, into: &out,
                    visible: skipUntil == nil, decodeEntities: true)
            case .comment(let range):
                // Comment content is never visible; a labeled redaction inside
                // one still announces itself.
                emitSegment(
                    scalars, range, ordered, &emitted, into: &out,
                    visible: false, decodeEntities: false)
            }
        }
        return collapseWhitespace(out)
    }

    /// Plain text → visible text: redactions applied, invisibles stripped,
    /// original layout otherwise preserved.
    public static func render(plain: String, redactions: [Redaction]) -> String {
        let scalars = Array(plain.unicodeScalars)
        let ordered = redactions.enumerated().sorted {
            $0.element.range.lowerBound < $1.element.range.lowerBound
        }
        var emitted = Set<Int>()
        var out = ""
        emitSegment(
            scalars, 0..<scalars.count, ordered, &emitted, into: &out,
            visible: true, decodeEntities: false)
        return out
    }

    /// Emits one source range, splitting around redactions. Invisible regions
    /// (`visible: false`) contribute only placeholders, never text.
    private static func emitSegment(
        _ scalars: [Unicode.Scalar],
        _ range: Range<Int>,
        _ ordered: [(offset: Int, element: Redaction)],
        _ emitted: inout Set<Int>,
        into out: inout String,
        visible: Bool,
        decodeEntities: Bool
    ) {
        let clamped = max(0, range.lowerBound)..<min(scalars.count, range.upperBound)
        guard clamped.lowerBound < clamped.upperBound else { return }
        var cursor = clamped.lowerBound

        for (index, redaction) in ordered where redaction.range.overlaps(clamped) {
            let start = max(redaction.range.lowerBound, clamped.lowerBound)
            let end = min(redaction.range.upperBound, clamped.upperBound)
            if visible, start > cursor {
                appendVisible(scalars[cursor..<start], decodeEntities: decodeEntities, to: &out)
            }
            if !emitted.contains(index) {
                if let label = redaction.label {
                    out.append(placeholder(for: label))
                }
                emitted.insert(index)
            }
            cursor = max(cursor, end)
        }
        if visible, cursor < clamped.upperBound {
            appendVisible(scalars[cursor..<clamped.upperBound], decodeEntities: decodeEntities, to: &out)
        }
    }

    private static func appendVisible(
        _ slice: ArraySlice<Unicode.Scalar>, decodeEntities: Bool, to out: inout String
    ) {
        var text = ""
        text.unicodeScalars.append(contentsOf: slice)
        if decodeEntities {
            text = HTMLEntities.decode(text)
        }
        // Strip after decoding: entities can produce invisibles.
        var filtered = ""
        for scalar in text.unicodeScalars where !InvisibleCharacters.isInvisible(scalar) {
            filtered.unicodeScalars.append(scalar)
        }
        out.append(filtered)
    }

    private static func collapseWhitespace(_ text: String) -> String {
        var out = ""
        var pendingSpace = false
        var newlineRun = 0
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\n", "\r":
                newlineRun += 1
                pendingSpace = false
                if newlineRun <= 2, !out.isEmpty {
                    out.unicodeScalars.append("\n")
                }
            case " ", "\t":
                pendingSpace = true
            default:
                if pendingSpace, !out.isEmpty, out.last != "\n" {
                    out.append(" ")
                }
                pendingSpace = false
                newlineRun = 0
                out.unicodeScalars.append(scalar)
            }
        }
        while out.last == "\n" { out.removeLast() }
        return out
    }
}
