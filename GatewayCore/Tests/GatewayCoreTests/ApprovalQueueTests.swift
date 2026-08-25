import Foundation
import Testing
@testable import GatewayCore

private func tempQueue() -> ApprovalQueue {
    ApprovalQueue(
        directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("gateway-queue-\(UUID().uuidString)", isDirectory: true))
}

private func sendAction(createdAt: Date, expiryMinutes: Int = 15) -> PendingAction {
    PendingAction(
        kind: .send(.init(
            to: ["bob@example.com"], subject: "Hello", bodyText: "The full body text.")),
        createdAt: createdAt,
        expiresAt: createdAt.addingTimeInterval(Double(expiryMinutes) * 60))
}

@Suite struct ApprovalQueueTests {
    let epoch = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func approveThenExecuteLifecycle() throws {
        let queue = tempQueue()
        let action = sendAction(createdAt: epoch)
        try queue.enqueue(action)

        try queue.approve(id: action.id, at: epoch.addingTimeInterval(60))
        // Approved is not terminal: the app showed the body, execution still
        // needs it.
        guard case .send(let payload)? = queue.load(id: action.id)?.kind else {
            Issue.record("expected send kind")
            return
        }
        #expect(payload.bodyText == "The full body text.")

        try queue.markExecuted(id: action.id, at: epoch.addingTimeInterval(120))
        let final = queue.load(id: action.id)
        #expect(final?.status == .executed)
        #expect(final?.history.map(\.status) == [.pending, .approved, .executed])
        // Terminal: body dropped, envelope kept.
        guard case .send(let stripped)? = final?.kind else {
            Issue.record("expected send kind")
            return
        }
        #expect(stripped.bodyText == nil)
        #expect(stripped.to == ["bob@example.com"])
    }

    @Test func denyIsTerminalAndDropsBody() throws {
        let queue = tempQueue()
        let action = sendAction(createdAt: epoch)
        try queue.enqueue(action)
        try queue.deny(id: action.id, at: epoch.addingTimeInterval(30))
        let denied = queue.load(id: action.id)
        #expect(denied?.status == .denied)
        guard case .send(let payload)? = denied?.kind else {
            Issue.record("expected send kind")
            return
        }
        #expect(payload.bodyText == nil)
    }

    @Test func illegalTransitionsThrow() throws {
        let queue = tempQueue()
        let action = sendAction(createdAt: epoch)
        try queue.enqueue(action)
        try queue.deny(id: action.id, at: epoch)

        #expect(throws: ApprovalQueue.QueueError.self) {
            try queue.approve(id: action.id, at: epoch)
        }
        #expect(throws: ApprovalQueue.QueueError.self) {
            try queue.markExecuted(id: action.id, at: epoch)
        }
        #expect(throws: ApprovalQueue.QueueError.self) {
            try queue.approve(id: UUID(), at: epoch)  // notFound
        }
    }

    @Test func expirySweepOnlyTouchesOverduePending() throws {
        let queue = tempQueue()
        let overdue = sendAction(createdAt: epoch, expiryMinutes: 15)
        let fresh = sendAction(createdAt: epoch.addingTimeInterval(3600), expiryMinutes: 15)
        let approved = sendAction(createdAt: epoch, expiryMinutes: 15)
        try queue.enqueue(overdue)
        try queue.enqueue(fresh)
        try queue.enqueue(approved)
        try queue.approve(id: approved.id, at: epoch.addingTimeInterval(60))

        let expired = queue.expireStale(now: epoch.addingTimeInterval(16 * 60))
        #expect(expired == [overdue.id])
        #expect(queue.load(id: overdue.id)?.status == .expired)
        #expect(queue.load(id: fresh.id)?.status == .pending)
        #expect(queue.load(id: approved.id)?.status == .approved)
    }

    @Test func pruneDeletesOldTerminalOnly() throws {
        let queue = tempQueue()
        let oldDone = sendAction(createdAt: epoch)
        let oldPending = sendAction(createdAt: epoch)
        try queue.enqueue(oldDone)
        try queue.enqueue(oldPending)
        try queue.deny(id: oldDone.id, at: epoch)

        queue.prune(olderThanDays: 7, now: epoch.addingTimeInterval(8 * 86400))
        #expect(queue.load(id: oldDone.id) == nil)
        #expect(queue.load(id: oldPending.id) != nil)
    }

    @Test func corruptFileIsSkipped() throws {
        let queue = tempQueue()
        let action = sendAction(createdAt: epoch)
        try queue.enqueue(action)
        try Data("not json".utf8).write(
            to: queue.directory.appendingPathComponent("garbage.json"))
        #expect(queue.loadAll().count == 1)
    }

    @Test func approveAfterExpiryFlipsToExpiredAndThrows() throws {
        let queue = tempQueue()
        let action = sendAction(createdAt: epoch, expiryMinutes: 15)
        try queue.enqueue(action)

        // A click on a window that outlived its expiry must not resurrect
        // the action.
        #expect(throws: ApprovalQueue.QueueError.expiredBeforeDecision) {
            try queue.approve(id: action.id, at: epoch.addingTimeInterval(16 * 60))
        }
        #expect(queue.load(id: action.id)?.status == .expired)
    }

    @Test func executionClaimIsExclusiveAcrossInstances() throws {
        let queue = tempQueue()
        let sameDirectory = ApprovalQueue(directory: queue.directory)
        let action = sendAction(createdAt: epoch)
        try queue.enqueue(action)

        #expect(queue.claimForExecution(id: action.id))
        // A second gateway process (same directory) loses the claim race.
        #expect(!sameDirectory.claimForExecution(id: action.id))
        #expect(queue.claimAge(id: action.id, now: Date()) != nil)
    }

    @Test func pruneRemovesClaimWithAction() throws {
        let queue = tempQueue()
        let action = sendAction(createdAt: epoch)
        try queue.enqueue(action)
        try queue.deny(id: action.id, at: epoch)
        #expect(queue.claimForExecution(id: action.id))

        queue.prune(olderThanDays: 7, now: epoch.addingTimeInterval(8 * 86400))
        #expect(queue.load(id: action.id) == nil)
        #expect(queue.claimAge(id: action.id, now: epoch) == nil)
    }
}

@Suite struct ActionToolTests {
    @Test func sendEnqueuesPendingAndStatusToolReadsIt() async throws {
        let queue = tempQueue()
        // No IMAP traffic in this test; an empty script means any client use
        // would fail loudly.
        let transport = ScriptedTransport(entries: [])
        let context = GatewayToolContext(
            client: IMAPClient(transport: transport), queue: queue,
            identity: SendIdentity(address: "akash@example.com"))

        let result = await SendMessageTool(context: context).call(arguments: [
            "to": ["bob@example.com"], "subject": "Hi", "body_text": "Body",
        ])
        #expect(result.isError == false)
        guard case .text(let text)? = result.content.first,
              let json = JSONValue.parse(Data(text.utf8)),
              let actionID = json["action_id"]?.stringValue
        else {
            Issue.record("expected pending_approval payload")
            return
        }
        #expect(json["status"]?.stringValue == "pending_approval")

        let status = await GetActionStatusTool(context: context)
            .call(arguments: ["action_id": .string(actionID)])
        guard case .text(let statusText)? = status.content.first,
              let statusJSON = JSONValue.parse(Data(statusText.utf8))
        else {
            Issue.record("expected status payload")
            return
        }
        #expect(statusJSON["status"]?.stringValue == "pending")
        #expect(statusJSON["kind"]?.stringValue == "send")
    }
}
