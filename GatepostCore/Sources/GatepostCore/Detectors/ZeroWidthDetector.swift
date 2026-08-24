import Foundation

/// Detector 1: runs of invisible code points in decoded text.
///
/// Firing rule per maximal run of invisible scalars:
/// - the run contains a Unicode tag-block character (invisible ASCII smuggling
///   to an LLM — the real attack vector) → fire at any length, or
/// - run length ≥ 3 → fire.
/// A single isolated invisible does not fire. The soak showed why: the standard
/// marketing preheader spacer is a lone CGJ (U+034F) repeated with spaces
/// between, so it appears as dozens of length-1 runs — firing on those flagged
/// essentially every newsletter. A lone invisible carries no payload; the
/// genuine smuggling vector (tag characters) always comes in runs and is caught
/// explicitly. Pure short runs of soft hyphens / emoji ZWJ / Persian ZWNJ stay
/// quiet for the same reason. A byte-order mark at position 0 is a transport
/// artifact, not hiding.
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
        var runs: [(start: Int, end: Int)] = []

        var i = 0
        while i < scalars.count {
            guard InvisibleCharacters.isInvisible(scalars[i]) else {
                i += 1
                continue
            }
            let start = i
            var hasTagSmuggling = false
            while i < scalars.count && InvisibleCharacters.isInvisible(scalars[i]) {
                if InvisibleCharacters.smuggledASCII(of: scalars[i]) != nil {
                    hasTagSmuggling = true
                }
                i += 1
            }
            let length = i - start
            // Tag-block smuggling fires at any length; everything else needs a
            // run of ≥3. A lone invisible (even Set A) is not enough — see the
            // firing-rule note above.
            if hasTagSmuggling || length >= 3 {
                runs.append((start, i))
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
        run: (start: Int, end: Int),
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
