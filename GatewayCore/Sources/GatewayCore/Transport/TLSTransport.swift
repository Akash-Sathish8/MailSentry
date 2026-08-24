import Foundation
import Network

/// Implicit-TLS socket transport (IMAP 993 / SMTP 465). NWConnection is
/// internally thread-safe and continuations are one-shot locals, hence the
/// unchecked Sendable. STARTTLS (587-only providers) is a known gap, tracked
/// in the spec — the transport owns TLS from byte zero here.
public final class TLSTransport: StreamTransport, @unchecked Sendable {
    private let connection: NWConnection
    /// A server that accepts the connection and then goes silent would
    /// otherwise hang a read forever — NWConnection has no receive timeout of
    /// its own, so one is raced in here for every read.
    private let idleTimeoutSeconds: Double

    public init(host: String, port: UInt16, idleTimeoutSeconds: Double = 60) {
        self.connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? .init(integerLiteral: 993),
            using: .tls)
        self.idleTimeoutSeconds = idleTimeoutSeconds
    }

    /// Waits for the TLS handshake. `.waiting` (e.g. sandbox denial, no
    /// route) is bounded by the timeout rather than spinning forever.
    public func start(timeoutSeconds: Double = 15) async throws {
        let once = OnceFlag()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { [connection] state in
                switch state {
                case .ready:
                    if once.tryClaim() { continuation.resume() }
                case .failed(let error):
                    if once.tryClaim() {
                        connection.cancel()
                        continuation.resume(throwing: TransportError("connect failed: \(error)"))
                    }
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds) { [connection] in
                if once.tryClaim() {
                    connection.cancel()
                    continuation.resume(throwing: TransportError("connect timed out"))
                }
            }
        }
    }

    public func receive() async throws -> Data? {
        let once = OnceFlag()
        return try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
                data, _, isComplete, error in
                guard once.tryClaim() else { return }
                if let error {
                    continuation.resume(throwing: TransportError("receive failed: \(error)"))
                } else if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: Data())
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + idleTimeoutSeconds) { [connection] in
                if once.tryClaim() {
                    connection.cancel()
                    continuation.resume(
                        throwing: TransportError("read idle for \(Int(self.idleTimeoutSeconds))s; closing"))
                }
            }
        }
    }

    public func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(
                content: data,
                completion: .contentProcessed { error in
                    if let error {
                        continuation.resume(throwing: TransportError("send failed: \(error)"))
                    } else {
                        continuation.resume(returning: ())
                    }
                })
        }
    }

    public func close() async {
        connection.cancel()
    }
}

final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func tryClaim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
