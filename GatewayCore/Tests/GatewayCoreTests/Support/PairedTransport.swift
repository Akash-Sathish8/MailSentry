import Foundation
@testable import GatewayCore

/// One direction of an in-memory pipe: a byte-chunk queue with at most one
/// pending reader (each transport end has a single read loop).
actor PipeChannel {
    private var buffer: [Data] = []
    private var closed = false
    private var waiter: CheckedContinuation<Data?, Never>?

    func write(_ data: Data) {
        if let waiter {
            self.waiter = nil
            waiter.resume(returning: data)
        } else {
            buffer.append(data)
        }
    }

    func finish() {
        closed = true
        if let waiter {
            self.waiter = nil
            waiter.resume(returning: nil)
        }
    }

    func read() async -> Data? {
        if !buffer.isEmpty { return buffer.removeFirst() }
        if closed { return nil }
        return await withCheckedContinuation { waiter = $0 }
    }
}

/// Two connected in-memory StreamTransports: bytes sent on one end arrive at
/// the other end's receive(). Unlike ScriptedTransport there is no transcript
/// — both ends run real code, which is the point of the end-to-end tests
/// (our IMAPClient talking to our IMAPServerSession).
final class PipeEnd: StreamTransport, Sendable {
    private let incoming: PipeChannel
    private let outgoing: PipeChannel

    init(incoming: PipeChannel, outgoing: PipeChannel) {
        self.incoming = incoming
        self.outgoing = outgoing
    }

    func receive() async throws -> Data? {
        await incoming.read()
    }

    func send(_ data: Data) async throws {
        await outgoing.write(data)
    }

    func close() async {
        await outgoing.finish()
    }
}

func makeTransportPair() -> (client: PipeEnd, server: PipeEnd) {
    let clientToServer = PipeChannel()
    let serverToClient = PipeChannel()
    return (
        client: PipeEnd(incoming: serverToClient, outgoing: clientToServer),
        server: PipeEnd(incoming: clientToServer, outgoing: serverToClient)
    )
}
