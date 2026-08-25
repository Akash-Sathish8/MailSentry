import Foundation
import Testing
import GatepostCore
@testable import GatewayCore

/// The two halves of the codebase test each other: MirrorMessageBuilder
/// output goes into LocalMailStore exactly as the engine writes it
/// (engine→store is pinned in MirrorEngineTests), and our own IMAPClient
/// reads it back through IMAPServerSession over an in-memory pipe — the same
/// wire flow an agent's IMAP library uses against the imapd port.
@Suite struct LocalMirrorEndToEndTests {
    private func makeStore() -> LocalMailStore {
        LocalMailStore(
            directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("e2e-\(UUID().uuidString)", isDirectory: true))
    }

    private func startSession(store: LocalMailStore) -> (IMAPClient, Task<Void, Never>) {
        let (clientEnd, serverEnd) = makeTransportPair()
        let session = IMAPServerSession(
            transport: serverEnd, store: store,
            verifyCredentials: { $0 == "agent" && $1 == "secret" })
        let serverTask = Task { await session.run() }
        return (IMAPClient(transport: clientEnd), serverTask)
    }

    @Test func sanitizedCopyRoundTripsByteExact() async throws {
        let raw = Data(
            ("From: Ann <ann@example.com>\r\n"
                + "To: akash@example.com\r\n"
                + "Delivered-To: akash@example.com\r\n"
                + "Subject: Quarterly report\r\n"
                + "Message-ID: <report@example.com>\r\n"
                + "Date: Mon, 25 Aug 2026 09:00:00 +0000\r\n"
                + "Content-Type: text/plain\r\n"
                + "\r\n"
                + "The numbers look good.\r\n").utf8)
        let built = MirrorMessageBuilder().build(
            raw: raw, mailbox: "INBOX", uidValidity: 7, uid: 42)
        let store = makeStore()
        _ = try store.append(
            mailbox: "INBOX", message: built.data, internalDate: "25-Aug-2026 09:00:05 +0000")

        let (client, serverTask) = startSession(store: store)
        try await client.connect()
        try await client.login(username: "agent", password: "secret")

        let mailbox = try await client.examine("INBOX")
        #expect(mailbox.exists == 1)
        #expect(mailbox.uidValidity == store.loadIndex().uidValidity)

        let uids = try await client.uidSearch("ALL")
        #expect(uids == [1])

        // fetchSummaries exercises ENVELOPE + BODY.PEEK[HEADER.FIELDS …] —
        // the exact shapes the gateway's own reads depend on.
        let summaries = try await client.fetchSummaries(uids: uids)
        #expect(summaries.count == 1)
        #expect(summaries[0].envelope?.messageID == built.messageID)
        #expect(summaries[0].envelope?.subject == "Quarterly report")
        #expect(summaries[0].internalDate == "25-Aug-2026 09:00:05 +0000")
        // The builder deliberately does not preserve Delivered-To in copies —
        // attribution happened before mirroring.
        #expect(summaries[0].deliveredTo.isEmpty)
        // The loop-guard header must be visible to any client reading a copy
        // (this is also what exercises the HEADER.FIELDS section server-side).
        #expect(summaries[0].hasMirrorHeader)

        let body = try await client.fetchBody(uid: 1)
        #expect(body == built.data)

        await client.logout()
        await serverTask.value
    }

    @Test func writesBecomeVisibleOnReselect() async throws {
        // The cross-process staleness contract in one process: a session's
        // snapshot is stable until it re-selects, then new appends appear.
        let store = makeStore()
        let (client, serverTask) = startSession(store: store)
        try await client.connect()
        try await client.login(username: "agent", password: "secret")

        let before = try await client.examine("INBOX")
        #expect(before.exists == 0)

        _ = try store.append(
            mailbox: "INBOX",
            message: Data("Message-ID: <late@example.com>\r\n\r\nhello\r\n".utf8),
            internalDate: nil)

        let after = try await client.examine("INBOX")
        #expect(after.exists == 1)
        #expect(try await client.uidSearch("ALL") == [1])

        await client.logout()
        await serverTask.value
    }

    @Test func wrongCredentialsNeverReachTheMailbox() async throws {
        let store = makeStore()
        _ = try store.append(
            mailbox: "INBOX",
            message: Data("Message-ID: <secret@example.com>\r\n\r\nprivate\r\n".utf8),
            internalDate: nil)

        let (client, serverTask) = startSession(store: store)
        try await client.connect()
        await #expect(throws: IMAPError.self) {
            try await client.login(username: "agent", password: "not-the-password")
        }
        await client.logout()
        await serverTask.value
    }
}
