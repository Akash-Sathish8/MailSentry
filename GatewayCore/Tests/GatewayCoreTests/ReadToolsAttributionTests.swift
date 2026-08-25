import Foundation
import Testing
import GatepostCore
@testable import GatewayCore

/// The gateway half of the private-alias channel: read tools return only mail
/// positively attributed to the main address, and private mail is
/// indistinguishable from absent mail.
@Suite struct ReadToolsAttributionTests {
    private static let attribution = AddressAttribution(
        mainAddress: "akash@example.com", aliases: ["akash+shop@example.com"])

    private func makeContext(_ transcript: String, store: FindingStore? = nil) throws
        -> (GatewayToolContext, ScriptedTransport)
    {
        let transport = ScriptedTransport(entries: try loadTranscript(transcript))
        let client = IMAPClient(transport: transport)
        return (
            GatewayToolContext(client: client, store: store, attribution: Self.attribution),
            transport
        )
    }

    private func tempStore() throws -> FindingStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("attr-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return FindingStore(directory: directory)
    }

    @Test func listMessagesReturnsOnlyAttributedMail() async throws {
        let (context, transport) = try makeContext("022-list-attribution.transcript")
        try await context.client.connect()

        let result = await ListMessagesTool(context: context)
            .call(arguments: ["mailbox": "INBOX", "limit": 4])
        #expect(result.isError == false)
        guard case .text(let text)? = result.content.first,
              let json = JSONValue.parse(Data(text.utf8))
        else {
            Issue.record("expected JSON payload")
            return
        }
        let ids = json["messages"]?.arrayValue?.compactMap { $0["id"]?.stringValue } ?? []
        // 201 = To main, 203 = Delivered-To only, 204 = Cc main (dot variant
        // on a non-gmail domain does NOT match — a.kash stays private).
        #expect(ids.contains("INBOX/99:201"))
        #expect(ids.contains("INBOX/99:203"), "Delivered-To-only mail must be attributed")
        #expect(!ids.contains("INBOX/99:202"), "alias-addressed mail leaked into list_messages")
        #expect(!ids.contains("INBOX/99:204"), "dot-variant on non-gmail domain must not match")
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func summariesCarryDeliveredToAndCc() async throws {
        let (context, transport) = try makeContext("022-list-attribution.transcript")
        try await context.client.connect()
        _ = try await context.client.examine("INBOX")
        _ = try await context.client.uidSearch("ALL")
        let summaries = try await context.client.fetchSummaries(uids: [201, 202, 203, 204])

        let deliveredToOnly = summaries.first { $0.uid == 203 }
        #expect(deliveredToOnly?.deliveredTo == ["akash@example.com"])
        #expect(deliveredToOnly?.envelope?.subject == "Bcc style", "header fields literal must not clobber the envelope")
        let ccMessage = summaries.first { $0.uid == 204 }
        #expect(ccMessage?.envelope?.cc.first?.email == "a.kash@example.com")
        #expect(summaries.allSatisfy { !$0.hasMirrorHeader })
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func privateGetMessageIsIndistinguishableFromAbsent() async throws {
        let store = try tempStore()
        let (privateContext, privateTransport) = try makeContext(
            "023-get-message-private.transcript", store: store)
        try await privateContext.client.connect()
        let privateResult = await GetMessageTool(context: privateContext)
            .call(arguments: ["id": "INBOX/99:6"])

        let (absentContext, absentTransport) = try makeContext("024-get-message-absent.transcript")
        try await absentContext.client.connect()
        let absentResult = await GetMessageTool(context: absentContext)
            .call(arguments: ["id": "INBOX/99:6"])

        // Byte-identical results: no existence leak.
        #expect(privateResult == absentResult)
        #expect(privateResult.isError)

        // The private message had a zero-width finding; nothing may be
        // persisted about mail the agent is not allowed to see.
        #expect(store.loadAll().isEmpty, "private mail must not produce FindingRecords")

        let privateIssues = await privateTransport.issues()
        let absentIssues = await absentTransport.issues()
        #expect(privateIssues.isEmpty, "\(privateIssues)")
        #expect(absentIssues.isEmpty, "\(absentIssues)")
    }

    @Test func nilAttributionLeavesResultsUnfiltered() async throws {
        // Test-compat wiring: without an attribution config the filter is off.
        let transport = ScriptedTransport(entries: try loadTranscript("022-list-attribution.transcript"))
        let client = IMAPClient(transport: transport)
        let context = GatewayToolContext(client: client)
        try await client.connect()
        let result = await ListMessagesTool(context: context)
            .call(arguments: ["mailbox": "INBOX", "limit": 4])
        guard case .text(let text)? = result.content.first,
              let json = JSONValue.parse(Data(text.utf8))
        else {
            Issue.record("expected JSON payload")
            return
        }
        #expect(json["messages"]?.arrayValue?.count == 4)
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }
}
