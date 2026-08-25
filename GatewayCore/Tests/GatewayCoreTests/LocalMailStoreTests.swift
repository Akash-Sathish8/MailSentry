import Foundation
import Testing
@testable import GatewayCore

@Suite struct LocalMailStoreTests {
    private func makeStore(policy: LocalMailStore.Policy = .init()) -> LocalMailStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("safe-mailbox-tests-\(UUID().uuidString)", isDirectory: true)
        return LocalMailStore(directory: dir, policy: policy)
    }

    private func message(id: String, body: String = "hello") -> Data {
        Data("Message-ID: \(id)\r\nSubject: test\r\n\r\n\(body)\r\n".utf8)
    }

    @Test func appendRoundTrip() throws {
        let store = makeStore()
        let first = message(id: "<one@mirror.invalid>")
        let a = try store.append(mailbox: "INBOX", message: first, internalDate: nil)
        let b = try store.append(
            mailbox: "INBOX", message: message(id: "<two@mirror.invalid>"),
            internalDate: "01-Jan-2026 10:00:00 +0000")

        #expect(a.uid == 1)
        #expect(b.uid == 2)
        #expect(a.uidValidity == b.uidValidity)

        let mailbox = try store.examine("INBOX")
        #expect(mailbox.exists == 2)
        #expect(mailbox.uidNext == 3)
        #expect(mailbox.uidValidity == a.uidValidity)

        #expect(try store.uidSearch("ALL") == [1, 2])
        #expect(store.messageData(uid: 1) == first)

        let summaries = try store.fetchSummaries(uids: [1, 2])
        #expect(summaries.map(\.uid) == [1, 2])
        #expect(summaries[0].envelope?.messageID == "<one@mirror.invalid>")
        #expect(summaries[0].size == first.count)
        #expect(summaries[1].internalDate == "01-Jan-2026 10:00:00 +0000")
    }

    @Test func uidsAreNeverReusedAcrossPruning() throws {
        let store = makeStore(policy: .init(maxMessages: 2, maxAgeDays: 90))
        for n in 1...3 {
            _ = try store.append(
                mailbox: "INBOX", message: message(id: "<m\(n)@mirror.invalid>"), internalDate: nil)
        }
        // Oldest evicted, newest kept, and the next append continues counting.
        #expect(try store.uidSearch("ALL") == [2, 3])
        #expect(store.messageData(uid: 1) == nil)
        let next = try store.append(
            mailbox: "INBOX", message: message(id: "<m4@mirror.invalid>"), internalDate: nil)
        #expect(next.uid == 4)
    }

    @Test func orphanFromCrashBetweenEmlAndIndexIsOverwritten() throws {
        let store = makeStore()
        _ = try store.append(
            mailbox: "INBOX", message: message(id: "<m1@mirror.invalid>"), internalDate: nil)
        // Simulate a crash after the eml write but before the index publish:
        // an orphan sits at the next UID's path, unreferenced by the index.
        let orphan = store.directory
            .appendingPathComponent("messages").appendingPathComponent("2.eml")
        try Data("orphan bytes".utf8).write(to: orphan)
        #expect(try store.uidSearch("ALL") == [1])

        let retried = try store.append(
            mailbox: "INBOX", message: message(id: "<m2@mirror.invalid>"), internalDate: nil)
        #expect(retried.uid == 2)
        #expect(store.messageData(uid: 2) == message(id: "<m2@mirror.invalid>"))
        #expect(try store.uidSearch("ALL") == [1, 2])
    }

    @Test func corruptIndexRebuildsEmptyWithNewValidity() throws {
        let store = makeStore()
        let before = try store.append(
            mailbox: "INBOX", message: message(id: "<m1@mirror.invalid>"), internalDate: nil)
        try Data("not json".utf8).write(to: store.directory.appendingPathComponent("index.json"))

        let rebuilt = store.loadIndex()
        #expect(rebuilt.messages.isEmpty)
        #expect(rebuilt.uidValidity != before.uidValidity)
        #expect(rebuilt.uidValidity > before.uidValidity ?? 0)
        // Orphans from the dead index are gone, not resurrected.
        #expect(store.messageData(uid: 1) == nil)
    }

    @Test func invalidInternalDateIsOmitted() throws {
        let store = makeStore()
        _ = try store.append(
            mailbox: "INBOX", message: message(id: "<m1@mirror.invalid>"),
            internalDate: "* OK evil injection")
        let summaries = try store.fetchSummaries(uids: [1])
        #expect(summaries[0].internalDate == nil)
    }

    @Test func onlyInboxExists() {
        let store = makeStore()
        #expect(throws: IMAPError.self) {
            _ = try store.append(
                mailbox: "Archive", message: Data("x".utf8), internalDate: nil)
        }
        #expect(throws: IMAPError.self) { _ = try store.examine("Archive") }
        // INBOX is case-insensitive per RFC 3501.
        #expect(throws: Never.self) { _ = try store.examine("inbox") }
    }

    @Test func builderOutputDedupsByMessageID() throws {
        // The engine journals built.messageID and dedups by comparing it to
        // fetchSummaries' envelope messageID — the two must match exactly for
        // crash recovery to work against the local store.
        let raw = Data(
            ("From: a@example.com\r\nTo: b@example.com\r\nSubject: hi\r\n"
                + "Message-ID: <original@example.com>\r\n\r\nbody\r\n").utf8)
        let built = MirrorMessageBuilder().build(
            raw: raw, mailbox: "INBOX", uidValidity: 7, uid: 42)
        let store = makeStore()
        _ = try store.append(mailbox: "INBOX", message: built.data, internalDate: nil)
        let summaries = try store.fetchSummaries(uids: [1])
        #expect(summaries[0].envelope?.messageID == built.messageID)
    }
}
