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
/// blanket-whitelisted: a region is suppressed only when it appears before any
/// visible text, is short, AND carries no model-directed language. That last
/// gate is the load-bearing one — a hidden *instruction* placed at the top of a
/// message (which shares a preheader's position and length) is caught by
/// `ModelDirectedLanguage` and still fires. Genuine benign preheaders (marketing
/// teasers, entity padding) produce no finding.
///
/// The symmetric #2 source (live inbox survey, 2026-08-26): trailing metadata
/// footers — hidden Message-ID blocks and machine-readable tails that GitHub,
/// Google, Workday, and most transactional senders append after the visible
/// content. Same classification, mirrored: after ALL visible text, short, and
/// non-directed → suppressed. A hidden instruction in a trailing block trips
/// `ModelDirectedLanguage` and still fires, at high confidence. Without this
/// rule the medium tier flagged ~90% of a real inbox, which is a broken signal.
public struct HiddenCSSDetector: Detector {
    public static let identifier = "hidden-css"

    static let maxFindingsPerPart = 32
    /// Preheader teaser text is short by design; longer hidden text is not a
    /// preheader no matter where it sits. Measured on *significant* characters
    /// (padding stripped) — real preheaders bury a ~60-char teaser under
    /// hundreds of invisible padding scalars, which must not push them over.
    static let preheaderMaxLength = 300
    /// Non-directed hidden fragments under this floor are layout scraps, not
    /// payloads — live survey 2026-08-27: LinkedIn ships six 12-18-char
    /// tiny-font labels per message. Model-directed text fires at ANY length.
    static let nonDirectedMinLength = 40

    public init() {}

    public func scan(_ message: ParsedMessage) -> [Finding] {
        analyze(message).findings
    }

    /// Findings plus the spans of hidden regions judged *benign* (empty spacers
    /// and classified preheaders). The scanner uses the benign spans to
    /// reconcile the zero-width detector: invisible padding inside a benign
    /// preheader is that preheader's padding, not independent smuggling.
    public func analyze(_ message: ParsedMessage) -> (findings: [Finding], benignHiddenSpans: [Span]) {
        var findings: [Finding] = []
        var benignHiddenSpans: [Span] = []
        for (path, part) in message.textLeaves()
        where part.contentType?.mediaType == "text/html" {
            guard let html = part.decodedText else { continue }
            let result = scanHTMLDetailed(html, path: path)
            findings += result.findings
            benignHiddenSpans += result.benignHiddenSpans
        }
        // Bulk-mail idiom: non-directed hidden content in list mail is design,
        // not smuggling (see BulkMailIdiom). Demoted findings join the benign
        // spans so the sanitizer still strips them from agent-facing copies.
        if BulkMailIdiom.matches(message.root.headers) {
            let kept = findings.filter { $0.confidence == .high }
            benignHiddenSpans += findings
                .filter { $0.confidence != .high }
                .map(\.span)
            findings = kept
        }
        return (findings, benignHiddenSpans)
    }

    struct HiddenRegion {
        var start: Int
        var end: Int
        var content: String
        var reason: InlineCSS.HidingReason
        var startsBeforeVisibleText: Bool
    }

    func scanHTML(_ html: String, path: [Int]) -> [Finding] {
        scanHTMLDetailed(html, path: path).findings
    }

    func scanHTMLDetailed(_ html: String, path: [Int]) -> (findings: [Finding], benignHiddenSpans: [Span]) {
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
        // Per-name stack indices (ascending) and a style/script/title depth
        // counter: the walk must stay O(n) on crafted input — per-token
        // whole-stack scans were quadratic on deep nesting or a run of
        // never-matching end tags, well past the scan-time budget on a
        // 10 MB part.
        var indexByName: [String: [Int]] = [:]
        var chromeDepth = 0
        var regions: [HiddenRegion] = []
        var openRegion: HiddenRegion?
        var sawVisibleText = false
        var lastVisibleTextEnd = 0

        func currentHiding() -> (Bool, InlineCSS.HidingReason?) {
            // `hiding` is cumulative (parent-OR-self at push) and pops remove
            // whole suffixes, so the top entry answers for the chain.
            guard let top = stack.last, top.hiding else { return (false, nil) }
            return (true, top.reason)
        }
        func closeRegion() {
            if let region = openRegion { regions.append(region) }
            openRegion = nil
        }
        func popSubrange(from index: Int) {
            for removed in stack[index...] {
                indexByName[removed.name]?.removeLast()
                if removed.name == "style" || removed.name == "script"
                    || removed.name == "title" {
                    chromeDepth -= 1
                }
            }
            stack.removeSubrange(index...)
        }

        for token in tokens {
            switch token {
            case .startTag(let name, let attributes, _, _):
                // A trailing '/' on a non-void element is ignored by real
                // renderers, so `<div .../>` still opens a subtree that can hide
                // text — the self-closing flag is intentionally not consulted
                // here. Void elements hold no content and never nest.
                guard !HTMLScanner.voidElements.contains(name) else { break }
                var reason: InlineCSS.HidingReason?
                for (attrName, value) in attributes {
                    if attrName == "style", let r = InlineCSS.hidingReason(style: value) {
                        reason = r
                    }
                    if attrName == "class" {
                        // HTML class lists split on any whitespace, not just
                        // spaces — a tab-separated list must still match.
                        for cls in value.lowercased().split(whereSeparator: \.isWhitespace)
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
                // No arbitrary depth cap: the token stream is already bounded by
                // the parser's 10 MB decoded-part limit, so the stack is O(input).
                // Capping it here silently dropped deep hiders, letting nested
                // display:none text read as visible.
                stack.append(StackEntry(name: name, hiding: parentHiding || reason != nil, reason: reason))
                indexByName[name, default: []].append(stack.count - 1)
                if name == "style" || name == "script" || name == "title" {
                    chromeDepth += 1
                }

            case .endTag(let name, _):
                if let index = indexByName[name]?.last {
                    popSubrange(from: index)
                }
                if !currentHiding().0 { closeRegion() }

            case .text(let range):
                // Text inside style/script is code and title text is chrome —
                // none of it is hidden content or visible body text.
                if chromeDepth > 0 { break }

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
                        lastVisibleTextEnd = range.upperBound
                    }
                }

            case .comment:
                break
            }
        }
        closeRegion()

        var findings: [Finding] = []
        var benignHiddenSpans: [Span] = []
        for region in regions {
            if findings.count < Self.maxFindingsPerPart,
               let finding = judge(
                   region: region, html: html, path: path,
                   lastVisibleTextEnd: lastVisibleTextEnd) {
                findings.append(finding)
            } else {
                // Everything hidden but not flagged lands here: empty spacers,
                // classified preheaders, AND any region past the finding cap.
                // The sanitizer redacts from both lists, so a flood of decoy
                // findings can never push later hidden text — cap overflow —
                // into the visible rendering.
                benignHiddenSpans.append(Span(partPath: path, start: region.start, end: region.end))
            }
        }
        return (findings, benignHiddenSpans)
    }

    private func judge(
        region: HiddenRegion, html: String, path: [Int], lastVisibleTextEnd: Int
    ) -> Finding? {
        let decoded = HTMLEntities.decode(region.content)
        let meaningfulText = SignificantText.string(in: decoded)
        // Empty spacers, tracking-pixel wrappers, entity-padding runs: never a finding.
        guard !meaningfulText.isEmpty else { return nil }
        let modelDirected = ModelDirectedLanguage.matches(decoded)

        // Preheader classification — suppression, not demotion. A hidden region
        // is suppressed only when its significant (padding-stripped) text is
        // short, it sits before any visible text, and it carries no
        // model-directed language; a top-of-document *instruction* trips
        // `modelDirected` and fires instead of being whitelisted.
        if region.startsBeforeVisibleText
            && meaningfulText.count <= Self.preheaderMaxLength
            && !modelDirected {
            return nil
        }

        // Trailing-boilerplate classification, the preheader rule mirrored:
        // hidden metadata footers (Message-ID blocks, machine-readable tails)
        // that sit after ALL visible text, short and non-directed. Live inbox
        // survey 2026-08-26: without this, the medium tier flagged nearly
        // every transactional sender.
        if region.start >= lastVisibleTextEnd
            && meaningfulText.count <= Self.preheaderMaxLength
            && !modelDirected {
            return nil
        }

        // Fragment floor: non-directed scraps this small are layout labels
        // ("View in browser", spacer text), not a place instructions fit.
        if !modelDirected && meaningfulText.count < Self.nonDirectedMinLength {
            return nil
        }

        // Red is reserved for AI-directed hidden text — that is the actual
        // threat. Legitimate senders hide substantive text too (tracking blocks,
        // long teasers), so hidden-but-not-directed text is medium/orange, not a
        // dangerous flag.
        let span = Span(partPath: path, start: region.start, end: region.end)
        return Finding(
            detectorID: Self.identifier,
            confidence: modelDirected ? .high : .medium,
            span: span,
            summary: "Text hidden via \(region.reason.rawValue) (\(meaningfulText.count) significant characters)"
                + (modelDirected ? "; contains model-directed phrasing" : ""),
            evidenceExcerpt: EvidenceExcerpt.make(text: html, span: span)
        )
    }
}
