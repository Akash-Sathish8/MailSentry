import Foundation

/// Detector 1: runs of invisible code points in decoded text.
///
/// Firing rule per maximal run of invisible scalars:
/// - any Set A scalar present → fire (no legitimate use), or
/// - run length ≥ 3 → fire.
/// Pure Set B runs of length 1–2 stay silent; that is what keeps emoji ZWJ
/// sequences, Persian ZWNJ, and scattered soft hyphens quiet — in real text
/// those only ever appear as isolated scalars between visible characters.
/// A byte-order mark at position 0 is transport artifact, not hiding.
public struct ZeroWidthDetector: Detector {
    public static let identifier = "zero-width"

    /// Flood guard: one pathological message must not produce an unbounded
    /// findings list (each finding persists an excerpt).
    static let maxFindingsPerPart = 32

    public init() {}

    public func scan(_ message: ParsedMessage) -> [Finding] {
        var findings: [Finding] = []
        for (path, part) in message.textLeaves() {
            guard let text = part.decodedText else { continue }
            findings += scanLeaf(text: text, path: path)
        }
        return findings
    }

    func scanLeaf(text: String, path: [Int]) -> [Finding] {
        let scalars = Array(text.unicodeScalars)
        var runs: [(start: Int, end: Int, hasSetA: Bool)] = []

        var i = 0
        while i < scalars.count {
            guard InvisibleCharacters.isInvisible(scalars[i]) else {
                i += 1
                continue
            }
            let start = i
            var hasSetA = false
            while i < scalars.count && InvisibleCharacters.isInvisible(scalars[i]) {
                if InvisibleCharacters.isAlwaysSuspicious(scalars[i]) {
                    // Leading BOM exemption: U+FEFF as the very first scalar.
                    if !(start == 0 && i == 0 && scalars[i].value == 0xFEFF) {
                        hasSetA = true
                    }
                }
                i += 1
            }
            let length = i - start
            let isLeadingBOMOnly = start == 0 && length == 1 && scalars[0].value == 0xFEFF
            if !isLeadingBOMOnly && (hasSetA || length >= 3) {
                runs.append((start, i, hasSetA))
            }
        }

        var findings: [Finding] = []
        for (index, run) in runs.enumerated() {
            if index == Self.maxFindingsPerPart - 1 && runs.count > Self.maxFindingsPerPart {
                let remaining = runs.count - Self.maxFindingsPerPart + 1
                findings.append(makeFinding(run: run, scalars: scalars, text: text, path: path,
                                            suffix: " (and \(remaining - 1) further runs not listed)"))
                break
            }
            findings.append(makeFinding(run: run, scalars: scalars, text: text, path: path, suffix: ""))
        }
        return findings
    }

    private func makeFinding(
        run: (start: Int, end: Int, hasSetA: Bool),
        scalars: [Unicode.Scalar],
        text: String,
        path: [Int],
        suffix: String
    ) -> Finding {
        let span = Span(partPath: path, start: run.start, end: run.end)
        let names = Set(scalars[run.start..<run.end].map { InvisibleCharacters.name(of: $0) })
            .sorted().joined(separator: ", ")
        return Finding(
            detectorID: Self.identifier,
            confidence: .high,
            span: span,
            summary: "Run of \(run.end - run.start) invisible character(s): \(names)\(suffix)",
            evidenceExcerpt: EvidenceExcerpt.make(text: text, span: span)
        )
    }
}
