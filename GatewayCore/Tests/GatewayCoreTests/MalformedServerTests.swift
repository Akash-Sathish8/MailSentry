import Foundation
import Testing
@testable import GatewayCore

@Suite struct MalformedServerTests {
    @Test func garbageGreetingIsStructuredError() async throws {
        let transport = ScriptedTransport(entries: try loadTranscript("016-garbage-greeting.transcript"))
        let client = IMAPClient(transport: transport)
        do {
            try await client.connect()
            Issue.record("connect should have thrown")
        } catch let error as IMAPError {
            #expect(error.kind == .parseError)
        }
    }

    @Test func smtpMailFromRejectionNamesThePhase() async throws {
        let transport = ScriptedTransport(
            entries: try loadTranscript("005-mailfrom-rejected.transcript", subdirectory: "Fixtures/smtp"))
        let client = SMTPClient(transport: transport)
        try await client.connect()
        _ = try await client.ehlo()
        do {
            try await client.send(from: "akash@example.com", to: ["b@example.com"], messageData: Data())
            Issue.record("send should have thrown")
        } catch let error as SMTPError {
            #expect(error.phase == .mailFrom)
            #expect(error.serverReply?.contains("rejected") == true)
        }
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func untaggedFloodIsBounded() async throws {
        // A server that answers LIST with an endless stream of untagged lines
        // must hit the flood cap, not grow memory forever. The scripted server
        // repeats one line well past the cap.
        let line = Data("* LIST (\\HasNoChildren) \"/\" \"X\"\r\n".utf8)
        var entries: [ScriptEntry] = [.serverSend(Data("* OK ready\r\n".utf8))]
        entries.append(.expectClient(Data("a1 LIST \"\" \"*\"\r\n".utf8)))
        var flood = Data()
        for _ in 0..<10_100 { flood.append(line) }
        entries.append(.serverSend(flood))
        let transport = ScriptedTransport(entries: entries)
        let client = IMAPClient(transport: transport)
        try await client.connect()
        do {
            _ = try await client.listMailboxes()
            Issue.record("expected flood error")
        } catch let error as IMAPError {
            #expect(error.message.contains("flood"))
        }
    }
}
