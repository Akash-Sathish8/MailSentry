import Foundation

/// One complete IMAP response unit: the logical line's text split around any
/// literals it carried. `segments.count == literals.count + 1`; the literal
/// `{N}` markers themselves are stripped from the text.
public struct RawIMAPResponse: Sendable, Equatable {
    public var segments: [String]
    public var literals: [Data]
    /// True when an oversized literal was consumed and discarded rather than
    /// buffered; the response shape survives, its payload does not.
    public var truncatedLiteral: Bool

    public init(segments: [String], literals: [Data] = [], truncatedLiteral: Bool = false) {
        self.segments = segments
        self.literals = literals
        self.truncatedLiteral = truncatedLiteral
    }

    public var joinedText: String { segments.joined(separator: " ") }
}

/// Byte-stream state machine that assembles chunks into logical IMAP
/// responses. Deliberately NOT line splitting: a `{N}` at end of line switches
/// to literal mode and consumes exactly N raw bytes — which may contain CRLFs
/// and braces — before the same logical line resumes.
public struct IMAPFrameAssembler: Sendable {
    public static let maxLiteralBytes = 32 * 1024 * 1024
    public static let maxLineBytes = 1024 * 1024
    /// Segments per logical response — a real response carries a handful; a
    /// server streaming tiny literal fragments forever must hit a wall.
    public static let maxSegmentsPerResponse = 10_000

    public struct OversizedLineError: Error, Sendable {}

    private var lineBuffer: [UInt8] = []
    private var segments: [String] = []
    private var literals: [Data] = []
    private var truncated = false
    private var literalRemaining = 0
    private var discardingLiteral = false
    private var currentLiteral = Data()
    private var pendingNonSync = false

    public init() {}

    /// Mid-literal state, exposed for the server side of the protocol: a
    /// client that announced `{N}` is waiting for a `+` continuation before it
    /// sends the bytes — not answering deadlocks the connection.
    public var isAwaitingLiteral: Bool { literalRemaining > 0 }
    public var pendingLiteralBytes: Int { literalRemaining }
    /// False for the `{N+}` LITERAL+ form, whose bytes arrive unprompted.
    public var awaitingContinuation: Bool { literalRemaining > 0 && !pendingNonSync }

    public mutating func append(_ chunk: Data) throws -> [RawIMAPResponse] {
        var responses: [RawIMAPResponse] = []
        let bytes = [UInt8](chunk)
        var index = 0
        while index < bytes.count {
            if literalRemaining > 0 {
                let take = min(literalRemaining, bytes.count - index)
                if !discardingLiteral {
                    currentLiteral.append(contentsOf: bytes[index..<index + take])
                }
                literalRemaining -= take
                index += take
                if literalRemaining == 0 {
                    literals.append(discardingLiteral ? Data() : currentLiteral)
                    if discardingLiteral { truncated = true }
                    currentLiteral = Data()
                    discardingLiteral = false
                }
                continue
            }

            let byte = bytes[index]
            index += 1
            if byte != 0x0A {
                lineBuffer.append(byte)
                if lineBuffer.count > Self.maxLineBytes {
                    lineBuffer = []
                    segments = []
                    literals = []
                    truncated = false
                    throw OversizedLineError()
                }
                continue
            }

            if lineBuffer.last == 0x0D { lineBuffer.removeLast() }
            let text = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer = []

            if let (count, stripped, nonSync) = Self.trailingLiteral(text) {
                segments.append(stripped)
                // A server streaming `x {1}` fragments forever must not grow
                // one logical response without bound — cap the segment count
                // and fail the session like any other protocol corruption.
                if segments.count > Self.maxSegmentsPerResponse {
                    lineBuffer = []
                    segments = []
                    literals = []
                    truncated = false
                    throw OversizedLineError()
                }
                if count == 0 {
                    literals.append(Data())
                } else {
                    literalRemaining = count
                    discardingLiteral = count > Self.maxLiteralBytes
                    pendingNonSync = nonSync
                }
            } else {
                segments.append(text)
                responses.append(
                    RawIMAPResponse(segments: segments, literals: literals, truncatedLiteral: truncated))
                segments = []
                literals = []
                truncated = false
            }
        }
        return responses
    }

    /// A line ending in `{N}` announces N literal bytes follow; `{N+}` is the
    /// LITERAL+ non-synchronizing form (tolerated, never advertised). Returns
    /// the count, the line with the marker removed, and the non-sync flag —
    /// or nil if the suffix isn't a literal marker.
    static func trailingLiteral(_ text: String) -> (count: Int, stripped: String, nonSync: Bool)? {
        guard text.hasSuffix("}"), let braceIndex = text.lastIndex(of: "{") else { return nil }
        var digits = text[text.index(after: braceIndex)..<text.index(before: text.endIndex)]
        var nonSync = false
        if digits.hasSuffix("+") {
            digits = digits.dropLast()
            nonSync = true
        }
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let count = Int(digits)
        else { return nil }
        return (count, String(text[..<braceIndex]), nonSync)
    }
}
