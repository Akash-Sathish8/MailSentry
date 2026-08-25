import Foundation

/// RFC 5322 header collection: splits a header block into name/value pairs with
/// proper unfolding.
///
/// Unfolding per RFC 5322 §2.2.3 removes only the CRLF of a fold; the leading
/// whitespace of the continuation line is part of the value and is preserved.
/// The full value is trimmed once at the edges after unfolding, so interior
/// spacing (including tabs from tab-folded headers) survives exactly as sent —
/// evidence views need to show what was really on the wire.
enum HeaderParser {
    static func collect(_ data: Data) -> (headers: [MIMEPart.Header], diagnostics: [ParseDiagnostic]) {
        var diagnostics: [ParseDiagnostic] = []

        guard let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1) else {
            diagnostics.append(
                ParseDiagnostic(
                    severity: .warning,
                    code: "undecodable-header-block",
                    detail: "Header block was not decodable as UTF-8 or ISO-8859-1."
                )
            )
            return ([], diagnostics)
        }

        var headers: [MIMEPart.Header] = []
        // Bare CR used as a line terminator (no LF) still splits — a header
        // hidden behind a lone \r must not silently merge into its neighbor.
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(
                separator: "\n",
                omittingEmptySubsequences: false
            )

        for rawLine in lines {
            let line = String(rawLine)
            if line.isEmpty { continue }

            if line.first == " " || line.first == "\t" {
                if !headers.isEmpty {
                    // Unfold: drop the line break, keep the continuation's
                    // leading whitespace.
                    headers[headers.count - 1].value += line
                } else {
                    diagnostics.append(
                        ParseDiagnostic(
                            severity: .warning,
                            code: "orphan-continuation-line",
                            detail: "Header block began with a folded continuation line."
                        )
                    )
                }
                continue
            }

            guard let colon = line.firstIndex(of: ":") else {
                diagnostics.append(
                    ParseDiagnostic(
                        severity: .warning,
                        code: "malformed-header-line",
                        detail: "Header line without a colon was skipped."
                    )
                )
                continue
            }

            // RFC 5322 forbids whitespace before the colon, but MTAs pass it
            // through — and an untrimmed "Content-Type " would fail every
            // exact-name lookup, silently downgrading the part to text/plain
            // and past the HTML detectors.
            let name = String(line[line.startIndex..<colon])
                .trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...])
            headers.append(MIMEPart.Header(name: name, value: value))
        }

        for i in headers.indices {
            headers[i].value = headers[i].value.trimmingCharacters(in: .whitespaces)
        }

        return (headers, diagnostics)
    }
}
