import Foundation
import Testing
@testable import GatewayCore

private func makeSession(_ transcript: String) throws -> (IMAPClient, ScriptedTransport) {
    let transport = ScriptedTransport(entries: try loadTranscript(transcript))
    return (IMAPClient(transport: transport), transport)
}

private let sampleMessage = Data("Subject: t\r\n\r\nhi\r\n".utf8)

@Suite struct IMAPAppendTests {
    @Test func appendHappyPath() async throws {
        let (client, transport) = try makeSession("017-append-ok.transcript")
        try await client.connect()
        let result = try await client.append(mailbox: "Safe", message: sampleMessage)
        #expect(result == AppendResult())
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func appendScrapesAppendUIDAndPassesValidDate() async throws {
        let (client, transport) = try makeSession("018-append-appenduid.transcript")
        try await client.connect()
        let result = try await client.append(
            mailbox: "Safe", message: sampleMessage,
            internalDate: "24-Aug-2026 09:00:05 +0000")
        #expect(result.uidValidity == 99)
        #expect(result.uid == 501)
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func appendRefusedBeforeContinuationNeverSendsLiteral() async throws {
        // The transcript contains no expectation for the literal bytes; if the
        // client sent them anyway, issues() reports unmatched client bytes.
        let (client, transport) = try makeSession("019-append-no-before-continuation.transcript")
        try await client.connect()
        do {
            _ = try await client.append(mailbox: "Safe", message: sampleMessage)
            Issue.record("append should have thrown")
        } catch let error as IMAPError {
            #expect(error.kind == .commandFailed)
            #expect(error.serverText?.contains("TOOBIG") == true)
        }
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func appendRejectedAfterLiteral() async throws {
        let (client, transport) = try makeSession("020-append-no-after-literal.transcript")
        try await client.connect()
        do {
            _ = try await client.append(mailbox: "Safe", message: sampleMessage)
            Issue.record("append should have thrown")
        } catch let error as IMAPError {
            #expect(error.kind == .commandFailed)
            #expect(error.serverText?.contains("Quota") == true)
        }
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func invalidInternalDateIsOmittedNotSent() async throws {
        // Injection-shaped date must not reach the wire: the transcript
        // expects the no-date command line, so sending anything else fails
        // byte matching.
        let (client, transport) = try makeSession("017-append-ok.transcript")
        try await client.connect()
        _ = try await client.append(
            mailbox: "Safe", message: sampleMessage,
            internalDate: "24-Aug-2026\" {5}\r\nEVIL")
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func examineCapturesUIDNext() async throws {
        let (client, transport) = try makeSession("021-uidnext-examine.transcript")
        try await client.connect()
        let selected = try await client.examine("INBOX")
        #expect(selected.uidValidity == 4242)
        #expect(selected.uidNext == 4392)
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func internalDateValidation() {
        #expect(IMAPCommandEncoder.validatedInternalDate("24-Aug-2026 09:00:05 +0000") != nil)
        #expect(IMAPCommandEncoder.validatedInternalDate(" 4-Aug-2026 09:00:05 -0700") != nil)
        #expect(IMAPCommandEncoder.validatedInternalDate("garbage") == nil)
        #expect(IMAPCommandEncoder.validatedInternalDate("24-Aug-2026\" {5}\r\nEVIL") == nil)
        #expect(IMAPCommandEncoder.validatedInternalDate("32-Foo-2026 09:00:05 +0000") == nil)
    }

    @Test func summariesCarryInternalDate() async throws {
        let (client, transport) = try makeSession("006-fetch-summaries.transcript")
        try await client.connect()
        let summaries = try await client.fetchSummaries(uids: [101, 102])
        #expect(summaries[0].internalDate == "24-Aug-2026 09:00:05 +0000")
        #expect(summaries[1].internalDate == nil)
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }
}
