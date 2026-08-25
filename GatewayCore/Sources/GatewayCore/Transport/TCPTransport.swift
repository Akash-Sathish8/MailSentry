import Foundation
import Network

/// Plain-TCP transport over an NWConnection, for both sides of the local
/// safe-mailbox port: accepted imapd connections and loopback dials
/// (`--check-local`, smoke scripts). No TLS by design — the listener binds
/// 127.0.0.1 only, the Proton-Bridge-style local trust model.
public final class TCPTransport: StreamTransport, @unchecked Sendable {
    private let connection: NWConnection
    private let idleTimeoutSeconds: Double
    /// Fires exactly once when the connection ends, however it ends — the
    /// listener uses it to release the connection slot.
    private let onClose: (@Sendable () -> Void)?
    private let closeOnce = OnceFlag()

    /// Dial-out (client) form.
    public init(host: String, port: UInt16, idleTimeoutSeconds: Double = 60) {
        self.connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? .init(integerLiteral: 1143),
            using: .tcp)
        self.idleTimeoutSeconds = idleTimeoutSeconds
        self.onClose = nil
    }

    /// Accepted-connection (server) form; `TCPServerListener` provides the
    /// already-created NWConnection.
    init(
        accepted connection: NWConnection, idleTimeoutSeconds: Double,
        onClose: (@Sendable () -> Void)? = nil
    ) {
        self.connection = connection
        self.idleTimeoutSeconds = idleTimeoutSeconds
        self.onClose = onClose
    }

    deinit {
        if closeOnce.tryClaim() {
            connection.cancel()
            onClose?()
        }
    }

    /// Waits for the connection to become ready. `.waiting` (sandbox denial,
    /// nothing listening) is bounded by the timeout rather than spinning.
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
        if closeOnce.tryClaim() {
            connection.cancel()
            onClose?()
        }
    }
}
