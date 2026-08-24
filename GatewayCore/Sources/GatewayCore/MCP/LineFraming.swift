import Foundation

/// Newline-delimited framing for the MCP stdio transport. Chunks arrive with
/// arbitrary boundaries; this accumulates them into complete lines and
/// enforces a hard cap so a runaway client can't buffer unbounded memory.
public struct LineFramer: Sendable {
    public static let maxLineLength = 4 * 1024 * 1024

    public struct LineTooLongError: Error, Sendable {}

    private var buffer = Data()

    public init() {}

    /// Appends a chunk and returns any newly completed lines (without their
    /// newline; a trailing CR is stripped for CRLF tolerance).
    public mutating func append(_ chunk: Data) throws -> [Data] {
        buffer.append(chunk)
        var lines: [Data] = []
        while let newlineIndex = buffer.firstIndex(of: 0x0A) {
            var line = buffer.subdata(in: buffer.startIndex..<newlineIndex)
            buffer.removeSubrange(buffer.startIndex...newlineIndex)
            if line.last == 0x0D { line.removeLast() }
            lines.append(line)
        }
        if buffer.count > Self.maxLineLength {
            buffer.removeAll(keepingCapacity: false)
            throw LineTooLongError()
        }
        return lines
    }

    /// Wraps an outgoing payload in the same framing.
    public static func frame(_ payload: Data) -> Data {
        var framed = payload
        framed.append(0x0A)
        return framed
    }
}
