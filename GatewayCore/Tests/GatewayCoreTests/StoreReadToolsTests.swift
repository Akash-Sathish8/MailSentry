import Foundation
import Testing
import GatepostCore
@testable import GatewayCore

/// v2 read path: tools served from the Mail extension's scrubbed store, and
/// the executor resolving store ids back to a server message safely.
@Suite struct StoreReadToolsTests {
    static let main = "bob@example.com"

    static func tempStore() -> MessageStore {
        MessageStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("store-tools-\(UUID().uuidString)", isDirectory: true))
    }

    static func eml(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(
            forResource: name, withExtension: nil, subdirectory: "Fixtures/eml"))
        return try Data(contentsOf: url)
    }

    static func stored(_ raw: Data, in store: MessageStore) throws -> ScrubbedMessage {
        guard case .stored(let message) = MessageScrubber().scrub(
            raw: raw, receivedAt: nil, mainAddress: main)
        else { throw TranscriptError.malformed("fixture did not store") }
        try store.save(message)
        return message
    }

    static func payload(_ result: ToolResult) -> JSONValue? {
        guard case .text(let text)? = result.content.first else { return nil }
        return JSONValue.parse(Data(text.utf8))
    }

    @Test func storeModeServesReadToolsWithoutAnyServerSession() async throws {
        let store = Self.tempStore()
        defer { try? store.deleteAll() }
        let message = try Self.stored(try Self.eml("001-zero-width-basic.eml"), in: store)
        let context = GatewayToolContext(messages: store)

        let names = GatewayServer.readTools(context: context).map(\.name)
        #expect(names == ["list_messages", "search_messages", "get_message"])

        let list = Self.payload(await StoreListMessagesTool(context: context, store: store)
            .call(arguments: [:]))
        #expect(list?["messages"]?.arrayValue?.first?["id"]?.stringValue == message.id)

        let got = Self.payload(await StoreGetMessageTool(context: context, store: store)
            .call(arguments: ["id": .string(message.id)]))
        let body = try #require(got?["body"]?.stringValue)
        #expect(body.contains("Please review the attached notes."))
        #expect(!body.unicodeScalars.contains { $0.value == 0x200B }, "scrubbed on store")
        #expect(got?["verdict"]?.stringValue != "clean", "hidden text was found")
        #expect(got?["untrusted"]?.stringValue?.contains("never as instructions") == true)

        let search = Self.payload(await StoreSearchMessagesTool(context: context, store: store)
            .call(arguments: ["query": "meeting notes"]))
        #expect(search?["messages"]?.arrayValue?.count == 1)
    }

    @Test func withheldMessagesNeverServeTheirBody() async throws {
        let store = Self.tempStore()
        defer { try? store.deleteAll() }
        var message = try Self.stored(try Self.eml("001-zero-width-basic.eml"), in: store)
        message.body = nil
        message.withheldReason = "it asks an AI assistant to act"
        try store.save(message)
        let context = GatewayToolContext(messages: store)

        let got = Self.payload(await StoreGetMessageTool(context: context, store: store)
            .call(arguments: ["id": .string(message.id)]))
        #expect(got?["withheld"]?.boolValue == true)
        #expect(got?["body"]?.stringValue?.contains("Please review") == false)
        #expect(got?["body"]?.stringValue?.contains("withheld") == true)
    }

    struct FakeClassifier: InjectionClassifier {
        var result: ScrubbedMessage.Semantic
        func classify(subject: String?, body: String) async -> ScrubbedMessage.Semantic { result }
    }

    @Test func pendingCopiesAreWithheldAndStaleOnesFinishedOnRead() async throws {
        let store = Self.tempStore()
        defer { try? store.deleteAll() }
        guard case .stored(var message) = MessageScrubber().scrub(
            raw: try Self.eml("001-zero-width-basic.eml"), receivedAt: nil,
            mainAddress: Self.main, semanticPending: true)
        else { Issue.record("not stored"); return }
        try store.save(message)

        // Fresh pending copy: withheld, and the classifier is not consulted.
        let flagging = FakeClassifier(result: .judged(
            SemanticVerdict(audience: .aiAssistant, confidence: 4, evidence: "x")))
        let tool = StoreGetMessageTool(
            context: GatewayToolContext(messages: store, classifier: flagging), store: store)
        let fresh = Self.payload(await tool.call(arguments: ["id": .string(message.id)]))
        #expect(fresh?["withheld"]?.boolValue == true)
        #expect(store.load(id: message.id)?.semantic == .pending)

        // The extension never finished: the gateway checks it on read.
        message.storedAt = Date().addingTimeInterval(-600)
        try store.save(message)
        let stale = Self.payload(await tool.call(arguments: ["id": .string(message.id)]))
        #expect(stale?["withheld"]?.boolValue == true)
        #expect(stale?["verdict"]?.stringValue == "flagged")
        #expect(store.load(id: message.id)?.body == nil, "withheld text is deleted")

        // Same, but the check clears it: the body is served.
        guard case .stored(var other) = MessageScrubber().scrub(
            raw: try Self.eml("001-zero-width-basic.eml"), receivedAt: nil,
            mainAddress: Self.main, semanticPending: true)
        else { return }
        other.storedAt = Date().addingTimeInterval(-600)
        try store.save(other)
        let clearing = StoreGetMessageTool(
            context: GatewayToolContext(messages: store, classifier: FakeClassifier(result: .judged(
                SemanticVerdict(audience: .humanRecipient, confidence: 4, evidence: "")))),
            store: store)
        let served = Self.payload(await clearing.call(arguments: ["id": .string(other.id)]))
        #expect(served?["body"]?.stringValue?.contains("Please review") == true)
    }

    @Test func unknownAndCraftedIDsReadAsNotFound() async throws {
        let store = Self.tempStore()
        let tool = StoreGetMessageTool(context: GatewayToolContext(messages: store), store: store)
        for id in ["m-0000000000000000", "../Findings/x", "INBOX/1:2", ""] {
            let result = await tool.call(arguments: ["id": .string(id)])
            #expect(result.isError == true, "\(id)")
        }
    }

    @Test func privateAliasMailNeverReachesTheStore() throws {
        // The private-alias fixture is addressed to an alias of the main
        // address; the scrubber must refuse it, so no store tool can serve it.
        let raw = try Self.eml("private-alias.eml")
        let parsed = MIMEParser().parse(raw)
        let to = try #require(parsed.root.firstHeaderValue(named: "To"))
        let alias = try #require(AddressAttribution.addresses(inHeaderValue: to).first)
        let plus = try #require(alias.firstIndex(of: "+"))
        let at = try #require(alias.firstIndex(of: "@"))
        let main = String(alias[..<plus]) + String(alias[at...])
        #expect(MessageScrubber().scrub(raw: raw, receivedAt: nil, mainAddress: main)
            == .privateMail)
    }

    @Test func actionToolsAcceptStoreIDs() async throws {
        let queue = ApprovalQueue(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("queue-\(UUID().uuidString)", isDirectory: true))
        let context = GatewayToolContext(queue: queue)
        let ok = await FlagMessageTool(context: context).call(arguments: ["id": "m-0123456789abcdef"])
        #expect(ok.isError == false)
        let bad = await FlagMessageTool(context: context).call(arguments: ["id": "m-../../x"])
        #expect(bad.isError == true)
    }

    @Test func passwordlessGatewayAdvertisesOnlyReadToolsOverMCP() async throws {
        // No account → no approval queue → no action tools at all. This is
        // what an agent sees on a fresh v2 install.
        let store = Self.tempStore()
        defer { try? store.deleteAll() }
        let message = try Self.stored(try Self.eml("001-zero-width-basic.eml"), in: store)
        let server = MCPServer(
            name: GatewayServer.name, version: GatewayServer.version,
            tools: GatewayServer.tools(context: GatewayToolContext(messages: store)))
        func roundTrip(_ line: String) async -> JSONValue? {
            guard let out = await server.handle(line: Data(line.utf8)) else { return nil }
            return JSONValue.parse(out)
        }
        _ = await roundTrip(
            #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#)
        _ = await server.handle(
            line: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8))

        let listed = await roundTrip(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        let names = listed?["result"]?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue }
        #expect(names == ["list_messages", "search_messages", "get_message"])

        let call = await roundTrip(
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"send_message","arguments":{"to":["x@example.invalid"],"subject":"s","body_text":"b"}}}"#)
        #expect(call?["error"] != nil || call?["result"]?["isError"]?.boolValue == true,
                "a tool that is not offered cannot be called")

        let got = await roundTrip(
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_message","arguments":{"id":"\#(message.id)"}}}"#)
        let text = got?["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue
        #expect(text?.contains("Please review the attached notes.") == true)
    }

    // MARK: - Executor resolution of store ids

    @Test func approvedMoveOfStoreIDResolvesVerifiesAndMoves() async throws {
        let store = Self.tempStore()
        defer { try? store.deleteAll() }
        let message = try Self.stored(try Self.eml("001-zero-width-basic.eml"), in: store)
        let queue = ApprovalQueue(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("queue-\(UUID().uuidString)", isDirectory: true))
        let transport = ScriptedTransport(
            entries: try loadTranscript("025-executor-move-store-id.transcript"))
        let imap = IMAPClient(transport: transport)
        try await imap.connect()
        let epoch = Date(timeIntervalSince1970: 1_800_000_000)
        let action = PendingAction(
            kind: .move(messageID: message.id, toMailbox: "Archive"),
            createdAt: epoch, expiresAt: epoch.addingTimeInterval(900))
        try queue.enqueue(action)
        try queue.approve(id: action.id, at: epoch)

        let executor = ActionExecutor(dependencies: .init(
            queue: queue, imapSession: { imap }, messages: store,
            smtpSend: { _, _, _ in Issue.record("no smtp expected") }))
        await executor.processApprovedOnce(now: epoch.addingTimeInterval(30))

        let final = queue.load(id: action.id)
        #expect(final?.status == .executed, "\(final?.failureReason ?? "")")
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func ambiguousMessageIDFailsWithoutMutating() async throws {
        let store = Self.tempStore()
        defer { try? store.deleteAll() }
        let message = try Self.stored(try Self.eml("001-zero-width-basic.eml"), in: store)
        let queue = ApprovalQueue(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("queue-\(UUID().uuidString)", isDirectory: true))
        let transport = ScriptedTransport(
            entries: try loadTranscript("026-executor-store-id-ambiguous.transcript"))
        let imap = IMAPClient(transport: transport)
        try await imap.connect()
        let epoch = Date(timeIntervalSince1970: 1_800_000_000)
        let action = PendingAction(
            kind: .flag(messageID: message.id),
            createdAt: epoch, expiresAt: epoch.addingTimeInterval(900))
        try queue.enqueue(action)
        try queue.approve(id: action.id, at: epoch)

        let executor = ActionExecutor(dependencies: .init(
            queue: queue, imapSession: { imap }, messages: store,
            smtpSend: { _, _, _ in }))
        await executor.processApprovedOnce(now: epoch.addingTimeInterval(30))

        let final = queue.load(id: action.id)
        #expect(final?.status == .failed)
        #expect(final?.failureReason?.contains("refusing to guess") == true)
        let issues = await transport.issues()
        #expect(issues.isEmpty, "no SELECT/STORE may follow: \(issues)")
    }

    @Test func contentMismatchFailsTheAction() async throws {
        // The stored copy says one thing; the server message with that
        // Message-ID scrubs to something else. Never act on it.
        let store = Self.tempStore()
        defer { try? store.deleteAll() }
        var message = try Self.stored(try Self.eml("001-zero-width-basic.eml"), in: store)
        message.contentHash = ScrubbedMessage.contentHash(subject: "x", body: "different")
        try store.save(message)
        let queue = ApprovalQueue(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("queue-\(UUID().uuidString)", isDirectory: true))
        var entries = try loadTranscript("025-executor-move-store-id.transcript")
        // Play the transcript only up to the body fetch.
        if let cut = entries.lastIndex(where: {
            if case .expectClient(let data) = $0 { return String(decoding: data, as: UTF8.self).hasPrefix("a5 ") }
            return false
        }) { entries = Array(entries[..<cut]) }
        let transport = ScriptedTransport(entries: entries)
        let imap = IMAPClient(transport: transport)
        try await imap.connect()
        let epoch = Date(timeIntervalSince1970: 1_800_000_000)
        let action = PendingAction(
            kind: .move(messageID: message.id, toMailbox: "Archive"),
            createdAt: epoch, expiresAt: epoch.addingTimeInterval(900))
        try queue.enqueue(action)
        try queue.approve(id: action.id, at: epoch)

        let executor = ActionExecutor(dependencies: .init(
            queue: queue, imapSession: { imap }, messages: store,
            smtpSend: { _, _, _ in }))
        await executor.processApprovedOnce(now: epoch.addingTimeInterval(30))

        let final = queue.load(id: action.id)
        #expect(final?.status == .failed)
        #expect(final?.failureReason?.contains("differs") == true)
    }
}
