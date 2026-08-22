import Foundation

/// One node in a parsed MIME tree. A whole message is just the root part, which
/// may carry `children` when it is `multipart`.
///
/// The tree is intentionally lossy in a controlled way: `rawBody` holds the
/// undecoded bytes for this part, `decodedText` is populated only for analyzable
/// `text/*` leaves, and everything else is marked `isOpaque` (recorded but not
/// decoded — attachments, S/MIME, etc.).
public struct MIMEPart: Equatable, Sendable {
    /// A single header, name in original case and value unfolded.
    public struct Header: Equatable, Sendable {
        public var name: String
        public var value: String

        public init(name: String, value: String) {
            self.name = name
            self.value = value
        }
    }

    public var headers: [Header]
    public var contentType: ContentType?
    public var rawBody: Data
    public var decodedText: String?
    public var children: [MIMEPart]
    public var isOpaque: Bool

    public init(
        headers: [Header] = [],
        contentType: ContentType? = nil,
        rawBody: Data = Data(),
        decodedText: String? = nil,
        children: [MIMEPart] = [],
        isOpaque: Bool = false
    ) {
        self.headers = headers
        self.contentType = contentType
        self.rawBody = rawBody
        self.decodedText = decodedText
        self.children = children
        self.isOpaque = isOpaque
    }

    /// First header value matching `name`, case-insensitively. The value is
    /// unfolded but otherwise raw — encoded words are left as sent.
    public func firstHeaderValue(named name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// Like `firstHeaderValue(named:)`, with RFC 2047 encoded-words decoded for
    /// display. Decoding diagnostics are dropped here; callers that need them
    /// (evidence capture) use `RFC2047.decode` directly.
    public func decodedHeaderValue(named name: String) -> String? {
        firstHeaderValue(named: name).map { RFC2047.decode($0).text }
    }
}

/// The result of parsing a message: the (possibly partial) tree plus any
/// diagnostics gathered along the way.
public struct ParsedMessage: Equatable, Sendable {
    public var root: MIMEPart
    public var diagnostics: [ParseDiagnostic]

    public init(root: MIMEPart, diagnostics: [ParseDiagnostic] = []) {
        self.root = root
        self.diagnostics = diagnostics
    }
}
