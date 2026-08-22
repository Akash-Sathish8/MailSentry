import Foundation

/// Hand-written, tolerant MIME parser — the portfolio centerpiece. It never
/// throws and never crashes: malformed input yields a partial tree plus
/// diagnostics.
///
/// This is the skeleton. It splits headers from body, does minimal header
/// collection (with basic unfolding), and parses `Content-Type`. Proper RFC 5322
/// header handling (encoded-words, quoted strings, comments), transfer-encoding
/// and charset decoding, and recursive multipart with depth/size caps are added
/// in subsequent tasks; each is guarded by its own fixtures.
public struct MIMEParser {
    /// Hard caps from the spec, surfaced here so later tasks share one source.
    public enum Limits {
        public static let maxNestingDepth = 8
        public static let maxDecodedPartBytes = 10 * 1024 * 1024
    }

    public init() {}

    public func parse(_ data: Data) -> ParsedMessage {
        var diagnostics: [ParseDiagnostic] = []
        let (headerBytes, bodyBytes) = Self.splitHeadersAndBody(data)
        let headers = Self.collectHeaders(headerBytes, diagnostics: &diagnostics)

        let contentType = headers
            .first { $0.name.caseInsensitiveCompare("Content-Type") == .orderedSame }
            .flatMap { ContentType.parse($0.value) }

        let root = MIMEPart(
            headers: headers,
            contentType: contentType,
            rawBody: bodyBytes,
            decodedText: nil,
            children: [],
            // A missing/unrecognized Content-Type defaults to text/plain per MIME,
            // so the root is only opaque when it explicitly names a non-text,
            // non-multipart type. Body decoding and multipart recursion land in
            // later tasks; for now the raw body is preserved on the root.
            isOpaque: contentType.map { !$0.isText && !$0.isMultipart } ?? false
        )

        return ParsedMessage(root: root, diagnostics: diagnostics)
    }

    // MARK: - Header / body split

    /// Splits at the first blank line, tolerating both CRLF and bare-LF line
    /// endings. If no blank line exists the whole input is treated as headers
    /// (a malformed, body-less message) and a diagnostic is not raised here —
    /// callers see an empty body.
    static func splitHeadersAndBody(_ data: Data) -> (headers: Data, body: Data) {
        let bytes = [UInt8](data)
        let cr: UInt8 = 0x0D
        let lf: UInt8 = 0x0A

        var i = 0
        while i < bytes.count {
            if bytes[i] == lf {
                // "\n\n"
                if i + 1 < bytes.count && bytes[i + 1] == lf {
                    let headers = Data(bytes[0..<i])
                    let body = Data(bytes[(i + 2)...])
                    return (headers, body)
                }
                // "\n\r\n"
                if i + 2 < bytes.count && bytes[i + 1] == cr && bytes[i + 2] == lf {
                    let headers = Data(bytes[0..<i])
                    let body = Data(bytes[(i + 3)...])
                    return (headers, body)
                }
                // "\r\n\r\n" — detect when we're sitting on the first LF of the pair
                if i >= 1 && bytes[i - 1] == cr
                    && i + 2 < bytes.count && bytes[i + 1] == cr && bytes[i + 2] == lf {
                    let headers = Data(bytes[0..<(i - 1)])
                    let body = Data(bytes[(i + 3)...])
                    return (headers, body)
                }
            }
            i += 1
        }
        return (data, Data())
    }

    // MARK: - Minimal header collection

    /// Collects headers into name/value pairs with basic unfolding (continuation
    /// lines beginning with space or tab are joined to the previous value).
    /// Full RFC 5322 semantics — encoded-words, quoted strings, comments — are a
    /// later task; this is enough for the skeleton to expose Subject/From/etc.
    static func collectHeaders(_ data: Data, diagnostics: inout [ParseDiagnostic]) -> [MIMEPart.Header] {
        guard let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1) else {
            diagnostics.append(
                ParseDiagnostic(
                    severity: .warning,
                    code: "undecodable-header-block",
                    detail: "Header block was not decodable as UTF-8 or ISO-8859-1."
                )
            )
            return []
        }

        var headers: [MIMEPart.Header] = []
        // Normalize CRLF to LF so folding logic has one case to handle.
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(
            separator: "\n",
            omittingEmptySubsequences: false
        )

        for rawLine in lines {
            let line = String(rawLine)
            if line.isEmpty { continue }

            if line.first == " " || line.first == "\t" {
                // Continuation of the previous header.
                if !headers.isEmpty {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    headers[headers.count - 1].value += " " + trimmed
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

            let name = String(line[line.startIndex..<colon])
            let value = String(line[line.index(after: colon)...])
                .trimmingCharacters(in: .whitespaces)
            headers.append(MIMEPart.Header(name: name, value: value))
        }

        return headers
    }
}
