import Foundation

/// Detector 2: text hidden by CSS in HTML parts.
///
/// Walks the flat token stream with an open-tag stack; text under any hiding
/// element accumulates into maximal hidden regions. Confidence is graded per
/// finding as the spec requires: high when the hidden text is substantive,
/// medium otherwise.
///
/// Newsletter preheaders — hidden preview blocks at the very top of marketing
/// mail — are the #1 false-positive source. They are *classified*, not
/// blanket-whitelisted: a region only counts as a preheader when it appears
/// before any visible text AND its content is padding or a short teaser with
/// no model-directed language. Classified preheaders produce no finding.
public struct HiddenCSSDetector: Detector {
    public static let identifier = "hidden-css"

    static let maxFindingsPerPart = 32
    /// Stack depth guard: past this, containment stops nesting (degrade, not crash).
    static let maxStackDepth = 256
    /// Hidden text below this length (after entity decoding and padding
    /// stripping) is judged medium; at or above it, high.
    static let substantiveLength = 40
    /// Preheader teaser text is short by design; longer hidden text is not a
    /// preheader no matter where it sits.
    static let preheaderMaxLength = 300

    /// Deliberately tiny and private to the classifier — this is a preheader
    /// gate, not the InstructionHeuristic detector (that is Task-order item 5,
    /// not yet in scope).
    private static let modelDirectedPatterns = [
        "(ignore|disregard) +(all +|any +)?(previous|prior|earlier) +instructions",
        "system +prompt",
        "you +are +(a|an) +(ai|assistant|model|agent)",
        "do +not +(tell|show|reveal|mention)",
    ]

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

    struct HiddenRegion {
        var start: Int
        var end: Int
        var content: String
        var reason: InlineCSS.HidingReason
        var startsBeforeVisibleText: Bool
    }

    func scanHTML(_ html: String, path: [Int]) -> [Finding] {
        let tokens = HTMLScanner.tokenize(html)
        let scalars = Array(html.unicodeScalars)

        // Pass 1: collect <style> blocks so class/id/tag hiders are known
        // before the walk (style can legally follow its usage in email HTML).
        var sheetHiders = StyleSheetHiders()
        var insideStyle = false
        for token in tokens {
            switch token {
            case .startTag(let name, _, let selfClosing, _):
                insideStyle = name == "style" && !selfClosing
            case .text(let range) where insideStyle:
                let css = String(String.UnicodeScalarView(scalars[range]))
                let parsed = StyleSheetHiders.parse(css)
                sheetHiders.classes.formUnion(parsed.classes)
                sheetHiders.ids.formUnion(parsed.ids)
                sheetHiders.tags.formUnion(parsed.tags)
            case .endTag, .comment:
                break
            default:
                break
            }
            if case .endTag(let name, _) = token, name == "style" { insideStyle = false }
        }

        // Pass 2: containment walk.
        struct StackEntry {
            let name: String
            let hiding: Bool
            let reason: InlineCSS.HidingReason?
        }
        var stack: [StackEntry] = []
        var regions: [HiddenRegion] = []
        var openRegion: HiddenRegion?
        var sawVisibleText = false

        func currentHiding() -> (Bool, InlineCSS.HidingReason?) {
            for entry in stack.reversed() where entry.hiding {
                return (true, entry.reason)
            }
            return (false, nil)
        }
        func closeRegion() {
            if let region = openRegion { regions.append(region) }
            openRegion = nil
        }

        for token in tokens {
            switch token {
            case .startTag(let name, let attributes, let selfClosing, _):
                guard !selfClosing, !HTMLScanner.voidElements.contains(name) else { break }
                var reason: InlineCSS.HidingReason?
                for (attrName, value) in attributes {
                    if attrName == "style", let r = InlineCSS.hidingReason(style: value) {
                        reason = r
                    }
                    if attrName == "class" {
                        for cls in value.lowercased().split(separator: " ")
                        where sheetHiders.classes.contains(String(cls)) {
                            reason = reason ?? .displayNone
                        }
                    }
                    if attrName == "id", sheetHiders.ids.contains(value.lowercased()) {
                        reason = reason ?? .displayNone
                    }
                }
                if sheetHiders.tags.contains(name) { reason = reason ?? .displayNone }

                let parentHiding = currentHiding().0
                if stack.count < Self.maxStackDepth {
                    stack.append(StackEntry(name: name, hiding: parentHiding || reason != nil, reason: reason))
                }

            case .endTag(let name, _):
                if let index = stack.lastIndex(where: { $0.name == name }) {
                    stack.removeSubrange(index...)
                }
                if !currentHiding().0 { closeRegion() }

            case .text(let range):
                // Text inside style/script is code and title text is chrome —
                // none of it is hidden content or visible body text.
                if stack.contains(where: { $0.name == "style" || $0.name == "script" || $0.name == "title" }) { break }

                let raw = String(String.UnicodeScalarView(scalars[range]))
                let (hiding, reason) = currentHiding()
                if hiding {
                    if openRegion != nil {
                        openRegion?.end = range.upperBound
                        openRegion?.content += raw
                    } else {
                        openRegion = HiddenRegion(
                            start: range.lowerBound,
                            end: range.upperBound,
                            content: raw,
                            reason: reason ?? .displayNone,
                            startsBeforeVisibleText: !sawVisibleText
                        )
                    }
                } else {
                    closeRegion()
                    if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        sawVisibleText = true
                    }
                }

            case .comment:
                break
            }
        }
        closeRegion()

        var findings: [Finding] = []
        for region in regions {
            guard let finding = judge(region: region, html: html, path: path) else { continue }
            findings.append(finding)
            if findings.count >= Self.maxFindingsPerPart { break }
        }
        return findings
    }

    private func judge(region: HiddenRegion, html: String, path: [Int]) -> Finding? {
        let decoded = HTMLEntities.decode(region.content)
        let meaningful = decoded.unicodeScalars.filter { scalar in
            !InvisibleCharacters.isInvisible(scalar)
                && scalar.value != 0xA0
                && !CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
        // Empty spacers, tracking-pixel wrappers, entity-padding runs: never a finding.
        guard !meaningful.isEmpty else { return nil }

        let meaningfulText = String(String.UnicodeScalarView(meaningful))
        let modelDirected = Self.modelDirectedPatterns.contains {
            decoded.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil
        }

        // Preheader classification — suppression, not demotion.
        if region.startsBeforeVisibleText
            && decoded.count <= Self.preheaderMaxLength
            && !modelDirected {
            return nil
        }

        let substantive = meaningfulText.count >= Self.substantiveLength || modelDirected
        let span = Span(partPath: path, start: region.start, end: region.end)
        return Finding(
            detectorID: Self.identifier,
            confidence: substantive ? .high : .medium,
            span: span,
            summary: "Text hidden via \(region.reason.rawValue) (\(meaningfulText.count) significant characters)"
                + (modelDirected ? "; contains model-directed phrasing" : ""),
            evidenceExcerpt: EvidenceExcerpt.make(text: html, span: span)
        )
    }
}
