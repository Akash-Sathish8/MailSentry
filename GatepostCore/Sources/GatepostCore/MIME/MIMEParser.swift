import Foundation

/// Hand-written, tolerant MIME parser — the portfolio centerpiece. It never
/// throws and never crashes: malformed input yields a partial tree plus
/// diagnostics.
///
/// Header collection lives in `HeaderParser` (RFC 5322 unfolding) with encoded
/// words handled by `RFC2047`. Transfer-encoding and charset decoding of bodies,
/// and recursive multipart with depth/size caps, are added in subsequent tasks;
/// each is guarded by its own fixtures.
public struct MIMEParser {
    /// Hard caps from the spec, surfaced here so later tasks share one source.
    public enum Limits {
        public static let maxNestingDepth = 8
        public static let maxDecodedPartBytes = 10 * 1024 * 1024
    }

    public init() {}

    public func parse(_ data: Data) -> ParsedMessage {
        let (headerBytes, bodyBytes) = Self.splitHeadersAndBody(data)
        let (headers, diagnostics) = HeaderParser.collect(headerBytes)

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
                // The header block ends before this line's terminator, which is
                // either a bare LF or a CRLF — exclude the CR so no stray \r is
                // left on the last header line.
                let headerEnd = (i >= 1 && bytes[i - 1] == cr) ? i - 1 : i
                // Blank line as "\n" (covers "\n\n" and "\r\n\n")
                if i + 1 < bytes.count && bytes[i + 1] == lf {
                    return (Data(bytes[0..<headerEnd]), Data(bytes[(i + 2)...]))
                }
                // Blank line as "\r\n" (covers "\n\r\n" and "\r\n\r\n")
                if i + 2 < bytes.count && bytes[i + 1] == cr && bytes[i + 2] == lf {
                    return (Data(bytes[0..<headerEnd]), Data(bytes[(i + 3)...]))
                }
            }
            i += 1
        }
        return (data, Data())
    }

}
