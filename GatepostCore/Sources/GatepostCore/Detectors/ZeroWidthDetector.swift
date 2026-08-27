import Foundation

/// Detector 1: runs of invisible code points in decoded text.
///
/// Firing rule per maximal run of invisible scalars:
/// - the run contains a Unicode tag-block character (invisible ASCII smuggling
///   to an LLM — the real attack vector) → fire at any length, high, or
/// - the run's non-override length ≥ 3 → fire, high, or
/// - the run contains a bidi override LRO/RLO → fire at any length, medium:
///   an override forces reversed display order onto what follows (spoofing),
///   which is direction abuse rather than structural invisibility, and
///   legitimate RTL mail never carries one (it uses marks and isolates).
/// Otherwise a single isolated invisible does not fire. The soak showed why:
/// the standard marketing preheader spacer is a lone CGJ (U+034F) repeated
/// with spaces between, so it appears as dozens of length-1 runs — firing on
/// those flagged essentially every newsletter. A lone invisible carries no
/// payload; the genuine smuggling vector (tag characters) always comes in runs
/// and is caught explicitly. Pure short runs of soft hyphens / emoji ZWJ /
/// Persian ZWNJ stay quiet for the same reason. A byte-order mark at position
/// 0 is a transport artifact, not hiding.
public struct ZeroWidthDetector: Detector {
    public static let identifier = "zero-width"

    /// Flood guard: one pathological message must not produce an unbounded
    /// findings list (each finding persists an excerpt).
    static let maxFindingsPerPart = 32

    /// Interspersed-invisible density rule: one Set-A invisible woven between
    /// every character or two defeats the run rule while hiding just as much.
    /// Short (1–2) non-firing runs whose gaps are 1–2 *significant* scalars
    /// cluster together; a cluster carrying ≥8 Set-A invisibles fires at
    /// medium. The gap rule is what keeps every legitimate spacer idiom
    /// silent: newsletter CGJ/ZWSP padding sits between spaces and NBSPs (gaps
    /// are not significant), URL soft-break hints sit several characters apart
    /// (gaps too long), and Persian ZWNJ / emoji ZWJ / soft hyphens are Set B
    /// — never counted, so a Set-B interleave stays quiet by design (ZWNJ
    /// between every pair of letters is how Persian morphology is written).
    static let densityMinCount = 8
    static let densityMaxGap = 2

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
        var runs: [(start: Int, end: Int, confidence: Confidence)] = []
        var shortRuns: [(start: Int, end: Int, setACount: Int)] = []

        var i = 0
        while i < scalars.count {
            guard InvisibleCharacters.isInvisible(scalars[i]) else {
                i += 1
                continue
            }
            let start = i
            var hasTagSmuggling = false
            var overrideCount = 0
            var setACount = 0
            while i < scalars.count && InvisibleCharacters.isInvisible(scalars[i]) {
                if InvisibleCharacters.smuggledASCII(of: scalars[i]) != nil {
                    hasTagSmuggling = true
                }
                if InvisibleCharacters.isBidiOverride(scalars[i]) {
                    overrideCount += 1
                }
                if InvisibleCharacters.isAlwaysSuspicious(scalars[i]) {
                    setACount += 1
                }
                i += 1
            }
            // Tag-block smuggling fires at any length; overrides don't count
            // toward the run threshold (they are their own signal, at medium);
            // everything else needs a run of ≥3. A lone invisible (even Set A)
            // is not enough — see the firing-rule note above.
            if hasTagSmuggling || (i - start) - overrideCount >= 3 {
                runs.append((start, i, .high))
            } else if overrideCount > 0 {
                runs.append((start, i, .medium))
            } else if i - start <= 2 {
                shortRuns.append((start, i, setACount))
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

        // Second pass: cluster the short runs whose gaps are short and fully
        // significant, count the Set-A invisibles they carry (see the
        // densityMinCount note).
        var clusters: [(start: Int, end: Int, count: Int)] = []
        var open: (start: Int, end: Int, count: Int)?
        for run in shortRuns {
            if let cluster = open,
               run.start - cluster.end <= Self.densityMaxGap,
               scalars[cluster.end..<run.start].allSatisfy(SignificantText.isSignificant) {
                open = (cluster.start, run.end, cluster.count + run.setACount)
            } else {
                if let cluster = open { clusters.append(cluster) }
                open = (run.start, run.end, run.setACount)
            }
        }
        if let cluster = open { clusters.append(cluster) }

        for cluster in clusters where cluster.count >= Self.densityMinCount {
            guard findings.count < Self.maxFindingsPerPart else { break }
            let span = Span(partPath: path, start: cluster.start, end: cluster.end)
            let names = Set(scalars[cluster.start..<cluster.end]
                .filter(InvisibleCharacters.isAlwaysSuspicious)
                .map { InvisibleCharacters.name(of: $0) })
                .sorted().joined(separator: ", ")
            findings.append(Finding(
                detectorID: Self.identifier,
                confidence: .medium,
                span: span,
                summary: "\(cluster.count) invisible characters interleaved with visible text: \(names)",
                evidenceExcerpt: EvidenceExcerpt.make(text: text, span: span)
            ))
        }
        return findings
    }

    private func makeFinding(
        run: (start: Int, end: Int, confidence: Confidence),
        scalars: [Unicode.Scalar],
        text: String,
        path: [Int],
        suffix: String
    ) -> Finding {
        let span = Span(partPath: path, start: run.start, end: run.end)
        let names = Set(scalars[run.start..<run.end].map { InvisibleCharacters.name(of: $0) })
            .sorted().joined(separator: ", ")
        let summary = run.confidence == .medium
            ? "Directional override character(s) — display-order spoofing: \(names)\(suffix)"
            : "Run of \(run.end - run.start) invisible character(s): \(names)\(suffix)"
        return Finding(
            detectorID: Self.identifier,
            confidence: run.confidence,
            span: span,
            summary: summary,
            evidenceExcerpt: EvidenceExcerpt.make(text: text, span: span)
        )
    }
}
