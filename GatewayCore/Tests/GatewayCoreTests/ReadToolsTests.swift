import Foundation
import Testing
import GatepostCore
@testable import GatewayCore

private func makeContext(_ transcript: String, store: FindingStore? = nil) throws
    -> (GatewayToolContext, ScriptedTransport)
{
    let transport = ScriptedTransport(entries: try loadTranscript(transcript))
    let client = IMAPClient(transport: transport)
    return (GatewayToolContext(client: client, store: store), transport)
}

private func tempStore() throws -> FindingStore {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("gateway-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return FindingStore(directory: directory)
}

@Suite struct GatewayMessageIDTests {
    @Test func roundTripsWithSlashesAndColonsInMailbox() {
        let id = GatewayMessageID.format(mailbox: "Work/2026: Q3", uidValidity: 42, uid: 7)
        let parsed = GatewayMessageID.parse(id)
        #expect(parsed?.mailbox == "Work/2026: Q3")
        #expect(parsed?.uidValidity == 42)
        #expect(parsed?.uid == 7)
    }

    @Test func rejectsGarbage() {
        #expect(GatewayMessageID.parse("nonsense") == nil)
        #expect(GatewayMessageID.parse("a/b:c") == nil)
    }
}

@Suite struct ReadToolsTests {
    @Test func getMessageSanitizesBodyAndRecordsFinding() async throws {
        let store = try tempStore()
        let (context, transport) = try makeContext("012-get-message.transcript", store: store)
        try await context.imap().connect()

        let result = await GetMessageTool(context: context)
            .call(arguments: ["id": "INBOX/99:5"])
        #expect(result.isError == false)
        guard case .text(let text)? = result.content.first,
              let json = JSONValue.parse(Data(text.utf8))
        else {
            Issue.record("expected JSON text content")
            return
        }

        // The zero-width fixture is flagged; the hidden run is redacted and
        // no invisible scalar survives into the agent-visible body.
        #expect(json["verdict"]?.stringValue == "flagged")
        #expect(json["removed_content"]?.arrayValue?.contains(.string("zero-width")) == true)
        let body = json["body"]?.stringValue ?? ""
        #expect(body.contains("[MailSentry removed hidden content: zero-width]"))
        #expect(body.contains("Please review the attached notes."))
        #expect(!body.unicodeScalars.contains { $0.value == 0x200B || $0.value == 0xFEFF })
        #expect(json["subject"]?.stringValue == "Meeting notes")

        // Finding persisted through the shared pipeline, tagged as gateway.
        let records = store.loadAll()
        #expect(records.count == 1)
        #expect(records.first?.source == .gateway)
        #expect(records.first?.findings.contains { $0.detectorID == "zero-width" } == true)

        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func getMessageRejectsStaleUIDValidity() async throws {
        let (context, transport) = try makeContext("013-get-message-stale.transcript")
        try await context.imap().connect()

        let result = await GetMessageTool(context: context)
            .call(arguments: ["id": "INBOX/99:5"])
        #expect(result.isError)
        guard case .text(let text)? = result.content.first else {
            Issue.record("expected text content")
            return
        }
        #expect(text.contains("stale_id"))
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func listMessagesThroughMCPServer() async throws {
        // Integration: the same flow an agent drives, through the MCP layer.
        let transport = ScriptedTransport(entries: try loadTranscript("014-list-messages.transcript"))
        let client = IMAPClient(transport: transport)
        try await client.connect()
        let server = MCPServer(
            name: GatewayServer.name, version: GatewayServer.version,
            tools: GatewayServer.tools(context: GatewayToolContext(client: client)))

        func roundTrip(_ line: String) async -> JSONValue? {
            guard let out = await server.handle(line: Data(line.utf8)) else { return nil }
            return JSONValue.parse(out)
        }

        _ = await roundTrip(
            #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#)
        _ = await server.handle(
            line: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8))
        let response = await roundTrip(
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_messages","arguments":{"mailbox":"INBOX","limit":2}}}"#)

        guard let text = response?["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue,
              let payload = JSONValue.parse(Data(text.utf8))
        else {
            Issue.record("no tool payload")
            return
        }
        let messages = payload["messages"]?.arrayValue ?? []
        #expect(messages.count == 2)
        #expect(messages.first?["id"]?.stringValue == "INBOX/99:101")
        #expect(messages.first?["subject"]?.stringValue == "Weekly digest")
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }
}
