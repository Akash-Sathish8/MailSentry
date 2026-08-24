import Foundation

/// stdin/stdout transport for the stdio MCP server shape: the client (e.g.
/// Claude Desktop) spawns the gateway and owns both pipes. POSIX descriptors
/// are used directly so no non-Sendable Foundation object crosses the
/// continuation, and blocking reads sit on a utility queue rather than a
/// cooperative-pool thread.
public struct StdioTransport: StreamTransport {
    public init() {
        // A dead client closes the read end of stdout; without this an EPIPE
        // becomes SIGPIPE and kills the process before it can exit cleanly.
        signal(SIGPIPE, SIG_IGN)
    }

    public func receive() async throws -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var buffer = [UInt8](repeating: 0, count: 4096)
                let count = read(0, &buffer, buffer.count)
                // Read errors and EOF both mean the conversation is over.
                continuation.resume(returning: count > 0 ? Data(buffer[0..<count]) : nil)
            }
        }
    }

    public func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .utility).async {
                let failure: String? = data.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return nil }
                    var offset = 0
                    while offset < raw.count {
                        let written = write(1, base.advanced(by: offset), raw.count - offset)
                        if written <= 0 { return "stdout write failed: errno \(errno)" }
                        offset += written
                    }
                    return nil
                }
                if let failure {
                    continuation.resume(throwing: TransportError(failure))
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    public func close() async {}
}
