import Foundation

/// Byte-stream abstraction under every protocol client and the MCP server.
/// Production code plugs in stdio or a TLS socket; tests plug in scripted
/// transports, which is what keeps live sockets out of `swift test`.
public protocol StreamTransport: Sendable {
    /// Returns the next chunk of bytes, or nil at end-of-stream. Chunk
    /// boundaries carry no meaning; framing is a layer above.
    func receive() async throws -> Data?
    func send(_ data: Data) async throws
    func close() async
}

public struct TransportError: Error, Sendable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}
