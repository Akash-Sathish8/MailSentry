import Foundation

/// Builds the sanitized evidence excerpt persisted with a finding: the span
/// with its hidden content made visible, plus enough surrounding context to
/// read, hard-capped at 500 characters.
///
/// This is the single place span offsets meet string indexing, so the bounds
/// clamp lives here — a corrupt or stale span degrades to a safe excerpt,
/// never a trap.
enum EvidenceExcerpt {
    static let maxLength = 500
    static let contextScalars = 120
    /// Ceiling on the *combined* length of all evidence excerpts persisted in one
    /// record. `maxLength` caps a single excerpt; without a total cap a message
    /// with many hidden regions could persist tens of KB of message-derived text
    /// (the spec's "~500 chars total" intent). `FindingRecord.make` enforces this
    /// by keeping excerpts for the highest-confidence findings first.
    static let maxTotalPerRecord = 2000

    static func make(text: String, span: Span) -> String {
        let scalars = Array(text.unicodeScalars)
        let start = max(0, min(span.start, scalars.count))
        let end = max(start, min(span.end, scalars.count))

        let leftStart = max(0, start - contextScalars)
        let rightEnd = min(scalars.count, end + contextScalars)

        var left = render(scalars[leftStart..<start])
        var spanText = render(scalars[start..<end])
        var right = render(scalars[end..<rightEnd])

        // Budget: context shrinks before the span ever does.
        if spanText.count > maxLength {
            spanText = String(spanText.prefix(maxLength - 1)) + "…"
            left = ""
            right = ""
        } else {
            var budget = maxLength - spanText.count
            if left.count + right.count > budget {
                let half = budget / 2
                // `keep` reserves one character for the ellipsis; when the budget
                // is 0 or 1 it collapses to nothing rather than a negative count
                // (suffix/prefix trap on negatives).
                if left.count > half {
                    let keep = max(0, half - 1)
                    left = keep == 0 ? "" : "…" + String(left.suffix(keep))
                }
                budget -= left.count
                if right.count > budget {
                    let keep = max(0, budget - 1)
                    right = keep == 0 ? "" : String(right.prefix(keep)) + "…"
                }
            }
        }

        let excerpt = left + spanText + right
        // Safety net: the cap is an invariant the corpus runner asserts.
        return excerpt.count <= maxLength ? excerpt : String(excerpt.prefix(maxLength))
    }

    /// Renders scalars with hidden content made visible: invisible code points
    /// become `⟨NAME⟩` tokens, repeats collapse to `⟨NAME×5⟩`, tag-block runs
    /// decode their smuggled ASCII as `⟨TAG:"…"⟩`. Newlines and tabs survive;
    /// other control characters become U+FFFD so the excerpt stays printable.
    static func render(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        var out = ""
        var i = scalars.startIndex
        while i < scalars.endIndex {
            let scalar = scalars[i]

            if InvisibleCharacters.smuggledASCII(of: scalar) != nil {
                var decoded = ""
                while i < scalars.endIndex, let ch = InvisibleCharacters.smuggledASCII(of: scalars[i]) {
                    decoded.append(ch)
                    i = scalars.index(after: i)
                }
                out += "⟨TAG:\"\(decoded)\"⟩"
                continue
            }

            if InvisibleCharacters.isInvisible(scalar) {
                let name = InvisibleCharacters.name(of: scalar)
                var count = 0
                while i < scalars.endIndex,
                      InvisibleCharacters.isInvisible(scalars[i]),
                      InvisibleCharacters.smuggledASCII(of: scalars[i]) == nil,
                      InvisibleCharacters.name(of: scalars[i]) == name {
                    count += 1
                    i = scalars.index(after: i)
                }
                out += count == 1 ? "⟨\(name)⟩" : "⟨\(name)×\(count)⟩"
                continue
            }

            if scalar == "\n" || scalar == "\t" {
                out.unicodeScalars.append(scalar)
            } else if scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) {
                out.append("\u{FFFD}")
            } else {
                out.unicodeScalars.append(scalar)
            }
            i = scalars.index(after: i)
        }
        return out
    }
}
