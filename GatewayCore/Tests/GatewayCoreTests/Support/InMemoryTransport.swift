import Foundation
@testable import GatewayCore

/// Scripted transport: hands out pre-cut chunks (so tests control exactly
/// where frame boundaries fall) and records everything the server sends.
actor InMemoryTransport: StreamTransport {
    private var inbox: [Data]
    private var outbox: [Data] = []

    init(chunks: [Data]) {
        self.inbox = chunks
    }

    func receive() async throws -> Data? {
        inbox.isEmpty ? nil : inbox.removeFirst()
    }

    func send(_ data: Data) async throws {
        outbox.append(data)
    }

    func close() async {}

    func sentFrames() -> [Data] {
        outbox
    }
}
