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
        /// Depth and size are capped but fan-out was not: a 10 MB body of
        /// bare boundary lines yields millions of empty parts, each with its
        /// own buffers — a hang, not a crash. Real multiparts carry a handful.
        public static let maxChildrenPerMultipart = 512
    }

    public init() {}

    public func parse(_ data: Data) -> ParsedMessage {
        var diagnostics: [ParseDiagnostic] = []
        let root = Self.buildPart(data, depth: 0, ancestorBoundaries: [], diagnostics: &diagnostics)
        // Subject/From are surfaced for display via `decodedHeaderValue`, which
        // decodes encoded-words lazily and drops any charset-fallback warning.
        // Attribute that warning to the parse here so an unknown-charset header
        // is recorded, matching the body-decode path.
        for name in ["Subject", "From"] {
            if let raw = root.firstHeaderValue(named: name), raw.contains("=?") {
                diagnostics += RFC2047.decode(raw).diagnostics
            }
        }
        return ParsedMessage(root: root, diagnostics: diagnostics)
    }

    /// Recursively builds one node of the MIME tree. Every failure path
    /// produces a partial part plus diagnostics — never nil, never a throw.
    static func buildPart(
        _ data: Data,
        depth: Int,
        ancestorBoundaries: [String],
        diagnostics: inout [ParseDiagnostic]
    ) -> MIMEPart {
        let (headerBytes, bodyBytes) = splitHeadersAndBody(data)
        let (headers, headerDiagnostics) = HeaderParser.collect(headerBytes)
        diagnostics += headerDiagnostics

        let contentType = headers
            .first { $0.name.caseInsensitiveCompare("Content-Type") == .orderedSame }
            .flatMap { ContentType.parse($0.value) }

        var part = MIMEPart(headers: headers, contentType: contentType, rawBody: bodyBytes)

        if let contentType, contentType.isMultipart {
            buildMultipartChildren(
                &part,
                boundaryParam: contentType.boundary,
                bodyBytes: bodyBytes,
                depth: depth,
                ancestorBoundaries: ancestorBoundaries,
                diagnostics: &diagnostics
            )
            return part
        }

        if let contentType, contentType.type == "message", contentType.subtype == "rfc822" {
            guard depth < Limits.maxNestingDepth else {
                part.isOpaque = true
                diagnostics.append(maxDepthDiagnostic(depth))
                return part
            }
            // The embedded message's wire bytes may themselves be transfer-
            // encoded (base64/QP). RFC 2045 restricts message/* to 7bit/8bit/
            // binary, but real senders violate that; decode first so a base64-
            // wrapped embedded message parses into real headers and text rather
            // than opaque noise a detector cannot read.
            let (embedded, transferDiagnostics) = TransferEncoding.decode(
                bodyBytes,
                encoding: part.firstHeaderValue(named: "Content-Transfer-Encoding")
            )
            diagnostics += transferDiagnostics
            // The embedded message becomes the single child; its own structure
            // (possibly multipart) unfolds beneath it.
            part.children = [
                buildPart(embedded, depth: depth + 1, ancestorBoundaries: ancestorBoundaries, diagnostics: &diagnostics)
            ]
            return part
        }

        if contentType.map({ $0.isText }) ?? true {
            // Missing Content-Type defaults to text/plain per MIME.
            let (text, decodeDiagnostics) = decodeTextBody(
                rawBody: bodyBytes,
                contentType: contentType,
                transferEncoding: part.firstHeaderValue(named: "Content-Transfer-Encoding")
            )
            part.decodedText = text
            diagnostics += decodeDiagnostics
        } else {
            part.isOpaque = true
        }
        return part
    }

    private static func buildMultipartChildren(
        _ part: inout MIMEPart,
        boundaryParam: String?,
        bodyBytes: Data,
        depth: Int,
        ancestorBoundaries: [String],
        diagnostics: inout [ParseDiagnostic]
    ) {
        guard depth < Limits.maxNestingDepth else {
            part.isOpaque = true
            diagnostics.append(maxDepthDiagnostic(depth))
            return
        }

        guard let boundary = boundaryParam, !boundary.isEmpty else {
            diagnostics.append(
                ParseDiagnostic(
                    severity: .error,
                    code: "missing-boundary-parameter",
                    detail: "Multipart content type without a boundary parameter."
                )
            )
            fallBackToText(&part, diagnostics: &diagnostics)
            return
        }

        // A nested multipart reusing an ancestor's boundary would have been
        // consumed by the ancestor's scanner; recursing would mis-split.
        guard !ancestorBoundaries.contains(boundary) else {
            diagnostics.append(
                ParseDiagnostic(
                    severity: .error,
                    code: "boundary-collision",
                    detail: "Nested multipart reuses an ancestor's boundary; part left opaque."
                )
            )
            part.isOpaque = true
            return
        }

        let split = MultipartSplitter.split(body: bodyBytes, boundary: boundary)

        guard split.sawAnyBoundary else {
            diagnostics.append(
                ParseDiagnostic(
                    severity: .error,
                    code: "boundary-not-found",
                    detail: "Declared boundary never appears in the body."
                )
            )
            fallBackToText(&part, diagnostics: &diagnostics)
            return
        }

        if !split.sawEndBoundary {
            diagnostics.append(
                ParseDiagnostic(
                    severity: .warning,
                    code: "missing-end-boundary",
                    detail: "Multipart body has no terminating boundary; parts kept as found."
                )
            )
        }

        if split.parts.count > Limits.maxChildrenPerMultipart {
            diagnostics.append(
                ParseDiagnostic(
                    severity: .warning,
                    code: "part-count-cap",
                    detail: "Multipart with \(split.parts.count) children truncated to \(Limits.maxChildrenPerMultipart)."
                )
            )
        }
        part.children = split.parts.prefix(Limits.maxChildrenPerMultipart).map {
            buildPart(
                $0,
                depth: depth + 1,
                ancestorBoundaries: ancestorBoundaries + [boundary],
                diagnostics: &diagnostics
            )
        }
    }

    /// Structurally broken multipart: decode the raw body as text so the
    /// detectors still get to scan whatever is in there.
    private static func fallBackToText(_ part: inout MIMEPart, diagnostics: inout [ParseDiagnostic]) {
        let (text, decodeDiagnostics) = decodeTextBody(
            rawBody: part.rawBody,
            contentType: part.contentType,
            transferEncoding: part.firstHeaderValue(named: "Content-Transfer-Encoding")
        )
        part.decodedText = text
        diagnostics += decodeDiagnostics
    }

    private static func maxDepthDiagnostic(_ depth: Int) -> ParseDiagnostic {
        ParseDiagnostic(
            severity: .warning,
            code: "max-depth-exceeded",
            detail: "Nested structure at depth \(depth) exceeds the limit of \(Limits.maxNestingDepth); left opaque."
        )
    }

    /// Transfer-decode then charset-decode a text body. Shared with Task 4's
    /// multipart recursion, which calls it once per text leaf.
    static func decodeTextBody(
        rawBody: Data,
        contentType: ContentType?,
        transferEncoding: String?
    ) -> (text: String, diagnostics: [ParseDiagnostic]) {
        let (decoded, transferDiagnostics) = TransferEncoding.decode(rawBody, encoding: transferEncoding)
        let (text, charsetDiagnostic) = Charset.decode(
            decoded,
            // MIME's default is us-ascii, but honoring that would flag ordinary
            // real-world mail; UTF-8 is its superset and the pragmatic default.
            declaredLabel: contentType?.charset ?? "utf-8"
        )
        var diagnostics = transferDiagnostics
        if let charsetDiagnostic { diagnostics.append(charsetDiagnostic) }
        return (text, diagnostics)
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

        // A part with no headers at all begins directly with the blank
        // separator line — common for the text bodies of simple sub-parts.
        if bytes.first == lf {
            return (Data(), Data(bytes.dropFirst()))
        }
        if bytes.count >= 2 && bytes[0] == cr && bytes[1] == lf {
            return (Data(), Data(bytes.dropFirst(2)))
        }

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
