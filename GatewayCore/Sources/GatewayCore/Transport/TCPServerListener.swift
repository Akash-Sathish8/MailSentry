import Foundation
import Network

/// Loopback-only TCP listener for the local safe-mailbox IMAP port. Binds
/// 127.0.0.1 AND requires the loopback interface (belt and braces — this
/// socket must never be reachable off-machine). One started `TCPTransport`
/// is handed to `onConnection` per accepted connection, up to the cap;
/// excess connections are refused at accept.
public final class TCPServerListener: @unchecked Sendable {
    public struct Configuration: Sendable {
        public var port: UInt16
        public var maxConnections: Int
        /// Per-read idle cap on accepted connections; reaps sessions whose
        /// client vanished without a FIN.
        public var connectionIdleSeconds: Double

        public init(
            port: UInt16 = 1143, maxConnections: Int = 32,
            connectionIdleSeconds: Double = 900
        ) {
            self.port = port
            self.maxConnections = maxConnections
            self.connectionIdleSeconds = connectionIdleSeconds
        }
    }

    private let configuration: Configuration
    private let onConnection: @Sendable (TCPTransport) -> Void
    private var listener: NWListener?
    private let activeConnections = Counter()

    public init(
        configuration: Configuration = Configuration(),
        onConnection: @escaping @Sendable (TCPTransport) -> Void
    ) {
        self.configuration = configuration
        self.onConnection = onConnection
    }

    /// Binds and starts accepting. Throws when the port cannot be bound
    /// (already in use, entitlement missing) — the caller owns retry policy.
    public func start() async throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredInterfaceType = .loopback
        guard let port = NWEndpoint.Port(rawValue: configuration.port) else {
            throw TransportError("invalid port \(configuration.port)")
        }
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: port)

        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw TransportError("listener create failed: \(error)")
        }
        self.listener = listener

        listener.newConnectionHandler = { [configuration, activeConnections, onConnection] connection in
            guard activeConnections.increment(ifBelow: configuration.maxConnections) else {
                connection.cancel()
                return
            }
            let transport = TCPTransport(
                accepted: connection,
                idleTimeoutSeconds: configuration.connectionIdleSeconds,
                onClose: { activeConnections.decrement() })
            Task {
                do {
                    try await transport.start()
                    onConnection(transport)
                } catch {
                    await transport.close()
                }
            }
        }

        let once = OnceFlag()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.tryClaim() { continuation.resume() }
                case .failed(let error):
                    if once.tryClaim() {
                        listener.cancel()
                        continuation.resume(throwing: TransportError("bind failed: \(error)"))
                    }
                default:
                    break
                }
            }
            listener.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
                if once.tryClaim() {
                    listener.cancel()
                    continuation.resume(throwing: TransportError("bind timed out"))
                }
            }
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        func increment(ifBelow cap: Int) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard value < cap else { return false }
            value += 1
            return true
        }

        func decrement() {
            lock.lock()
            defer { lock.unlock() }
            value = max(0, value - 1)
        }
    }
}
