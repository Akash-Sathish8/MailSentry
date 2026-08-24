import Foundation
import Testing
import GatepostCore
@testable import GatewayCore

private func makeSession(_ transcript: String) throws -> (IMAPClient, ScriptedTransport) {
    let transport = ScriptedTransport(entries: try loadTranscript(transcript))
    return (IMAPClient(transport: transport), transport)
}

private func expectClean(_ transport: ScriptedTransport) async {
    let issues = await transport.issues()
    #expect(issues.isEmpty, "\(issues)")
}

@Suite struct IMAPClientTests {
    @Test func loginSucceedsAndCapturesCapabilities() async throws {
        let (client, transport) = try makeSession("001-login-ok.transcript")
        try await client.connect()
        try await client.login(username: "akash@example.com", password: "swordfish")
        #expect(await client.capabilities.contains("IMAP4REV1"))
        await expectClean(transport)
    }

    @Test func loginFailureCarriesServerText() async throws {
        let (client, transport) = try makeSession("002-login-no.transcript")
        try await client.connect()
        do {
            try await client.login(username: "akash@example.com", password: "swordfish")
            Issue.record("login should have thrown")
        } catch let error as IMAPError {
            #expect(error.kind == .commandFailed)
            #expect(error.serverText?.contains("Invalid credentials") == true)
        }
        await expectClean(transport)
    }

    @Test func listParsesAttributesAndEscapedNames() async throws {
        let (client, transport) = try makeSession("003-list.transcript")
        try await client.connect()
        let mailboxes = try await client.listMailboxes()
        #expect(mailboxes.map(\.name) == ["INBOX", "Archive", "Sent \"Items\""])
        #expect(mailboxes[1].isSelectable == false)
        await expectClean(transport)
    }

    @Test func examineCapturesUIDValidityAndExists() async throws {
        let (client, transport) = try makeSession("004-examine.transcript")
        try await client.connect()
        let selected = try await client.examine("INBOX")
        #expect(selected.uidValidity == 3_857_529_045)
        #expect(selected.exists == 172)
        await expectClean(transport)
    }

    @Test func uidSearchReturnsUIDs() async throws {
        let (client, transport) = try makeSession("005-uid-search.transcript")
        try await client.connect()
        let uids = try await client.uidSearch("SINCE 1-Jan-2026")
        #expect(uids == [4_827_313, 4_827_943, 4_828_442])
        await expectClean(transport)
    }

    @Test func fetchSummariesParsesEnvelopesIncludingAllNil() async throws {
        let (client, transport) = try makeSession("006-fetch-summaries.transcript")
        try await client.connect()
        let summaries = try await client.fetchSummaries(uids: [101, 102])
        #expect(summaries.count == 2)
        #expect(summaries[0].envelope?.subject == "Weekly digest")
        #expect(summaries[0].envelope?.from.first?.email == "news@example.com")
        #expect(summaries[0].size == 2412)
        #expect(summaries[0].flags == ["\\Seen"])
        #expect(summaries[1].envelope == IMAPEnvelope())
        await expectClean(transport)
    }

    @Test func fetchBodyReturnsExactCorpusBytesAndScansDirty() async throws {
        let (client, transport) = try makeSession("007-fetch-body.transcript")
        try await client.connect()
        let body = try await client.fetchBody(uid: 5)

        let emlURL = Bundle.module.url(
            forResource: "001-zero-width-basic.eml", withExtension: nil, subdirectory: "Fixtures/eml")!
        #expect(body == (try Data(contentsOf: emlURL)))

        // The fetched bytes flow straight into the existing scan pipeline.
        let verdict = MessageScanner().scan(body)
        #expect(verdict.findings.contains { $0.detectorID == "zero-width" })
        await expectClean(transport)
    }

    @Test func oversizeBodyRefusedBeforeFetch() async throws {
        let (client, transport) = try makeSession("008-fetch-body-oversize.transcript")
        try await client.connect()
        do {
            _ = try await client.fetchBody(uid: 9)
            Issue.record("fetch should have thrown")
        } catch let error as IMAPError {
            #expect(error.kind == .tooLarge)
        }
        await expectClean(transport)
    }

    @Test func moveUsesMoveCapability() async throws {
        let (client, transport) = try makeSession("009-move-capability.transcript")
        try await client.connect()
        try await client.move(uid: 42, to: "Quarantine")
        await expectClean(transport)
    }

    @Test func moveFallsBackToCopyDeleteExpunge() async throws {
        let (client, transport) = try makeSession("010-move-fallback.transcript")
        try await client.connect()
        try await client.move(uid: 42, to: "Quarantine")
        await expectClean(transport)
    }

    @Test func dropMidLiteralIsStructuredError() async throws {
        let (client, transport) = try makeSession("011-drop-mid-literal.transcript")
        try await client.connect()
        do {
            _ = try await client.fetchBody(uid: 5)
            Issue.record("fetch should have thrown")
        } catch let error as IMAPError {
            #expect(error.kind == .connectionClosed)
        }
        _ = transport
    }
}
