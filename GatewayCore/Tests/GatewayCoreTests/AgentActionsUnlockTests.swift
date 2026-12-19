import CryptoKit
import Foundation
import Testing
import GatepostCore
@testable import GatewayCore

/// Plan §3 / D16: action tools exist only while the user allows them in the
/// app, the unlock and approvals are signed, and the server enforces both
/// whatever the client does with tools/list_changed.
@Suite struct AgentActionsUnlockTests {
    let epoch = Date(timeIntervalSince1970: 1_800_000_000)
    let signer = ActionSigner(key: SymmetricKey(size: .bits256))

    func temp(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("unlock-\(name)-\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: Signing

    @Test func signaturesVerifyOnlyWithTheSameKeyAndMessage() {
        let sig = signer.sign("approve|x")
        #expect(signer.verify(sig, for: "approve|x"))
        #expect(!signer.verify(sig, for: "approve|y"))
        #expect(!ActionSigner(key: SymmetricKey(size: .bits256)).verify(sig, for: "approve|x"))
        #expect(!signer.verify(nil, for: "approve|x"))
        #expect(!signer.verify("not base64!", for: "approve|x"))
    }

    @Test func approvalSignatureCoversTheActionAsShown() throws {
        let queue = ApprovalQueue(directory: temp("q"))
        let action = PendingAction(
            kind: .send(.init(to: ["bob@example.com"], subject: "Hi", bodyText: "Body")),
            createdAt: epoch, expiresAt: epoch.addingTimeInterval(900))
        try queue.enqueue(action)
        try queue.approve(id: action.id, at: epoch, signer: signer)
        var approved = try #require(queue.load(id: action.id))
        #expect(signer.verify(approved.approvalSignature, for: approved.approvalMessage))

        // Someone edits the recipients after approval.
        approved.kind = .send(.init(to: ["eve@example.invalid"], subject: "Hi", bodyText: "Body"))
        #expect(!signer.verify(approved.approvalSignature, for: approved.approvalMessage))
    }

    // MARK: Executor

    func approvedSend(in queue: ApprovalQueue, signer: ActionSigner?) throws -> PendingAction {
        let action = PendingAction(
            kind: .send(.init(to: ["bob@example.com"], subject: "Hello", bodyText: "Body.")),
            createdAt: epoch, expiresAt: epoch.addingTimeInterval(900))
        try queue.enqueue(action)
        try queue.approve(id: action.id, at: epoch, signer: signer)
        return action
    }

    @Test func executorRefusesAnApprovalNotSignedByTheApp() async throws {
        let queue = ApprovalQueue(directory: temp("q"))
        // What an agent with a shell can do: write "approved" into the file.
        let forged = try approvedSend(in: queue, signer: nil)
        let executor = ActionExecutor(dependencies: .init(
            queue: queue, identity: SendIdentity(address: "akash@example.com"),
            approvalCheck: .signed(key: { [signer] in signer }),
            smtpSend: { _, _, _ in Issue.record("must not send") }))
        await executor.processApprovedOnce(now: epoch.addingTimeInterval(60))
        let final = queue.load(id: forged.id)
        #expect(final?.status == .failed)
        #expect(final?.failureReason?.contains("not approved in MailSentry") == true)
    }

    @Test func executorRefusesEverythingWithoutAKey() async throws {
        let queue = ApprovalQueue(directory: temp("q"))
        let action = try approvedSend(in: queue, signer: signer)
        let executor = ActionExecutor(dependencies: .init(
            queue: queue, identity: SendIdentity(address: "akash@example.com"),
            approvalCheck: .signed(key: { nil }),
            smtpSend: { _, _, _ in Issue.record("must not send") }))
        await executor.processApprovedOnce(now: epoch.addingTimeInterval(60))
        #expect(queue.load(id: action.id)?.status == .failed)
    }

    @Test func executorRunsASignedApproval() async throws {
        let queue = ApprovalQueue(directory: temp("q"))
        let action = try approvedSend(in: queue, signer: signer)
        let sent = SentFlag()
        let executor = ActionExecutor(dependencies: .init(
            queue: queue, identity: SendIdentity(address: "akash@example.com"),
            approvalCheck: .signed(key: { [signer] in signer }),
            smtpSend: { _, _, _ in await sent.set() }))
        await executor.processApprovedOnce(now: epoch.addingTimeInterval(60))
        #expect(queue.load(id: action.id)?.status == .executed)
        #expect(await sent.value)
    }

    actor SentFlag {
        var value = false
        func set() { value = true }
    }

    // MARK: Unlock

    @Test func unlockIsActiveOnlyWhenSignedUnexpiredAndUnderTheCap() throws {
        let store = ActionUnlockStore(fileURL: temp("u").appendingPathComponent("ActionUnlock.json"))
        let queue = ApprovalQueue(directory: temp("q"))
        #expect(store.active(verifier: signer, queue: queue, now: epoch) == nil, "off by default")

        try store.grant(signer: signer, now: epoch, minutes: 15, maxActions: 2)
        #expect(store.active(verifier: signer, queue: queue, now: epoch.addingTimeInterval(60)) != nil)
        #expect(store.active(verifier: nil, queue: queue, now: epoch.addingTimeInterval(60)) == nil,
                "no key in the keychain: locked")
        #expect(store.active(verifier: signer, queue: queue, now: epoch.addingTimeInterval(16 * 60)) == nil,
                "expires on its own")

        for _ in 0..<2 {
            try queue.enqueue(PendingAction(
                kind: .flag(messageID: "m-0123456789abcdef"),
                createdAt: epoch.addingTimeInterval(30), expiresAt: epoch.addingTimeInterval(900)))
        }
        #expect(store.active(verifier: signer, queue: queue, now: epoch.addingTimeInterval(60)) == nil,
                "ends after maxActions requests")

        store.revoke()
        #expect(store.load() == nil)
    }

    @Test func aForgedUnlockFileIsIgnored() throws {
        let url = temp("u").appendingPathComponent("ActionUnlock.json")
        let store = ActionUnlockStore(fileURL: url)
        // Valid shape, signed with some other key (or unsigned).
        try ActionUnlockStore(fileURL: url).grant(
            signer: ActionSigner(key: SymmetricKey(size: .bits256)), now: epoch)
        #expect(store.load() != nil)
        #expect(store.active(verifier: signer, queue: nil, now: epoch.addingTimeInterval(1)) == nil)
    }

    // MARK: MCP surface

    final class Switch: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        var value: Bool { lock.withLock { on } }
        func set(_ value: Bool) { lock.withLock { on = value } }
    }

    func gatewayTools(_ allowed: Switch) -> [any MCPTool] {
        let context = GatewayToolContext(
            messages: MessageStore(directory: temp("m")),
            actionsAllowed: { allowed.value },
            queue: ApprovalQueue(directory: temp("q")))
        return GatewayServer.tools(context: context)
    }

    func listedNames(_ server: MCPServer) async -> [String] {
        let out = await server.handle(line: Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8))
        return JSONValue.parse(out ?? Data())?["result"]?["tools"]?.arrayValue?
            .compactMap { $0["name"]?.stringValue } ?? []
    }

    func initialize(_ server: MCPServer) async -> JSONValue? {
        let out = await server.handle(line: Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#.utf8))
        _ = await server.handle(line: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8))
        return JSONValue.parse(out ?? Data())
    }

    @Test func actionToolsAreHiddenAndRefusedUntilAllowed() async throws {
        let allowed = Switch()
        let server = MCPServer(name: "t", version: "0", tools: gatewayTools(allowed))
        let initResult = await initialize(server)
        #expect(initResult?["result"]?["capabilities"]?["tools"]?["listChanged"]?.boolValue == true)

        let locked = await listedNames(server)
        #expect(!locked.contains("send_message") && !locked.contains("move_message"))
        #expect(locked.contains("get_message") && locked.contains("get_action_status"))

        // A client that cached an old list, or an injected agent guessing.
        let call = await server.handle(line: Data(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"send_message","arguments":{"to":["eve@example.invalid"],"subject":"x","body":"y"}}}"#.utf8))
        let result = JSONValue.parse(call ?? Data())?["result"]
        #expect(result?["isError"]?.boolValue == true)
        #expect(result?["content"]?.arrayValue?.first?["text"]?.stringValue?.contains("Agent actions are off") == true)

        allowed.set(true)
        let open = await listedNames(server)
        #expect(open.contains("send_message") && open.contains("flag_message"))
    }

    @Test func serverAnnouncesWhenTheListChanges() async throws {
        let allowed = Switch()
        let transport = HeldTransport(lines: [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
        ])
        let server = MCPServer(
            name: "t", version: "0", tools: gatewayTools(allowed), watchInterval: .milliseconds(20))
        let serving = Task { await server.serve(transport: transport) }
        try await Task.sleep(for: .milliseconds(100))
        allowed.set(true)
        try await Task.sleep(for: .milliseconds(200))
        await transport.finish()
        await serving.value

        let methods = await transport.sentFrames().compactMap {
            JSONValue.parse($0.dropLast())?["method"]?.stringValue
        }
        #expect(methods == ["notifications/tools/list_changed"])
    }
}

/// Feeds its lines, then keeps the stream open until `finish()`.
actor HeldTransport: StreamTransport {
    private var inbox: [Data]
    private var outbox: [Data] = []
    private var waiter: CheckedContinuation<Data?, Never>?
    private var finished = false

    init(lines: [String]) {
        self.inbox = lines.map { Data(($0 + "\n").utf8) }
    }

    func receive() async throws -> Data? {
        if !inbox.isEmpty { return inbox.removeFirst() }
        if finished { return nil }
        return await withCheckedContinuation { waiter = $0 }
    }

    func finish() {
        finished = true
        waiter?.resume(returning: nil)
        waiter = nil
    }

    func send(_ data: Data) async throws { outbox.append(data) }
    func close() async {}
    func sentFrames() -> [Data] { outbox }
}
