import Foundation
import Testing
@testable import GatewayCore

/// ScriptedTransport with the roles inverted: `.serverSend` feeds client
/// commands INTO the session; `.expectClient` asserts the session's replies
/// byte-for-byte. Expected values with dynamic parts (UIDVALIDITY, sizes)
/// are built from the store, keeping the transcripts exact.
@Suite struct IMAPServerSessionTests {
    private func client(_ line: String) -> ScriptEntry { .serverSend(Data("\(line)\r\n".utf8)) }
    private func server(_ line: String) -> ScriptEntry { .expectClient(Data("\(line)\r\n".utf8)) }

    private static let greeting = "* OK [CAPABILITY IMAP4rev1] MailSentry safe mailbox ready"
    private static let loginOK = "OK [CAPABILITY IMAP4rev1] LOGIN completed"

    private let sampleMessage = Data(
        ("Message-ID: <m1@example.com>\r\n"
            + "Date: Mon, 25 Aug 2026 09:00:00 +0000\r\n"
            + "From: Ann <ann@example.com>\r\n"
            + "To: akash@example.com\r\n"
            + "Delivered-To: akash@example.com\r\n"
            + "Subject: Hello\r\n"
            + "\r\n"
            + "body line\r\n").utf8)

    private func makeStore(messages: [Data] = []) throws -> LocalMailStore {
        let store = LocalMailStore(
            directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("imapd-\(UUID().uuidString)", isDirectory: true))
        for message in messages {
            _ = try store.append(
                mailbox: "INBOX", message: message, internalDate: "25-Aug-2026 09:00:05 +0000")
        }
        return store
    }

    /// Runs the session over the transcript and returns transport issues —
    /// empty means every expected byte matched and nothing was left over.
    private func runSession(
        _ entries: [ScriptEntry], store: LocalMailStore
    ) async -> [String] {
        let transport = ScriptedTransport(entries: entries)
        let session = IMAPServerSession(
            transport: transport, store: store,
            verifyCredentials: { $0 == "agent" && $1 == "secret" })
        await session.run()
        // The session closes without a final receive; drain so trailing
        // expectClient entries are checked.
        _ = try? await transport.receive()
        return await transport.issues()
    }

    private func expectClean(_ entries: [ScriptEntry], store: LocalMailStore) async {
        let issues = await runSession(entries, store: store)
        #expect(issues.isEmpty, "\(issues)")
    }

    // MARK: - Login

    @Test func quotedLoginAndLogout() async throws {
        let store = try makeStore()
        await expectClean([
            server(Self.greeting),
            client("a1 LOGIN \"agent\" \"secret\""),
            server("a1 \(Self.loginOK)"),
            client("a2 LOGOUT"),
            server("* BYE MailSentry safe mailbox signing off"),
            server("a2 OK LOGOUT completed"),
        ], store: store)
    }

    @Test func literalLoginWithContinuations() async throws {
        // python imaplib's shape: each literal marker waits for "+".
        let store = try makeStore()
        await expectClean([
            server(Self.greeting),
            client("a1 LOGIN {5}"),
            server("+ OK"),
            client("agent {6}"),
            server("+ OK"),
            client("secret"),
            server("a1 \(Self.loginOK)"),
        ], store: store)
    }

    @Test func nonSyncLiteralLoginNeedsNoContinuation() async throws {
        let store = try makeStore()
        await expectClean([
            server(Self.greeting),
            .serverSend(Data("a1 LOGIN {5+}\r\nagent {6+}\r\nsecret\r\n".utf8)),
            server("a1 \(Self.loginOK)"),
        ], store: store)
    }

    @Test func wrongPasswordLocksOutAfterThreeAttempts() async throws {
        let store = try makeStore()
        await expectClean([
            server(Self.greeting),
            client("a1 LOGIN \"agent\" \"nope\""),
            server("a1 NO LOGIN failed"),
            client("a2 LOGIN \"agent\" \"still-nope\""),
            server("a2 NO LOGIN failed"),
            client("a3 LOGIN \"agent\" \"wrong\""),
            server("* BYE too many failed logins"),
            server("a3 NO LOGIN failed"),
        ], store: store)
    }

    @Test func preAuthCommandsAreRefused() async throws {
        let store = try makeStore()
        await expectClean([
            server(Self.greeting),
            client("a1 EXAMINE INBOX"),
            server("a1 NO please LOGIN first"),
            client("a2 UID FETCH 1 (BODY[])"),
            server("a2 NO please LOGIN first"),
        ], store: store)
    }

    // MARK: - Mailbox discovery and selection

    @Test func listRootAndPattern() async throws {
        let store = try makeStore()
        await expectClean([
            server(Self.greeting),
            client("a1 LOGIN agent secret"),
            server("a1 \(Self.loginOK)"),
            client("a2 LIST \"\" \"\""),
            server("* LIST (\\Noselect) \"/\" \"\""),
            server("a2 OK LIST completed"),
            client("a3 LIST \"\" \"*\""),
            server("* LIST (\\HasNoChildren) \"/\" INBOX"),
            server("a3 OK LIST completed"),
        ], store: store)
    }

    @Test func examineAndStatus() async throws {
        let store = try makeStore(messages: [sampleMessage])
        let index = store.loadIndex()
        await expectClean([
            server(Self.greeting),
            client("a1 LOGIN agent secret"),
            server("a1 \(Self.loginOK)"),
            client("a2 EXAMINE INBOX"),
            server("* 1 EXISTS"),
            server("* 0 RECENT"),
            server("* FLAGS ()"),
            server("* OK [PERMANENTFLAGS ()] read-only mailbox"),
            server("* OK [UIDVALIDITY \(index.uidValidity)] UIDs valid"),
            server("* OK [UIDNEXT 2] predicted next UID"),
            server("a2 OK [READ-ONLY] EXAMINE completed"),
            client("a3 STATUS INBOX (MESSAGES UIDNEXT)"),
            server("* STATUS INBOX (MESSAGES 1 UIDNEXT 2)"),
            server("a3 OK STATUS completed"),
            client("a4 SELECT Archive"),
            server("a4 NO no such mailbox"),
        ], store: store)
    }

    // MARK: - FETCH

    private func selectedPrologue(_ store: LocalMailStore) -> [ScriptEntry] {
        let index = store.loadIndex()
        return [
            server(Self.greeting),
            client("a1 LOGIN agent secret"),
            server("a1 \(Self.loginOK)"),
            client("a2 EXAMINE INBOX"),
            server("* \(index.messages.count) EXISTS"),
            server("* 0 RECENT"),
            server("* FLAGS ()"),
            server("* OK [PERMANENTFLAGS ()] read-only mailbox"),
            server("* OK [UIDVALIDITY \(index.uidValidity)] UIDs valid"),
            server("* OK [UIDNEXT \(index.uidNext)] predicted next UID"),
            server("a2 OK [READ-ONLY] EXAMINE completed"),
        ]
    }

    @Test func fetchMetadataAndEnvelope() async throws {
        let store = try makeStore(messages: [sampleMessage])
        let envelope = "(\"Mon, 25 Aug 2026 09:00:00 +0000\" \"Hello\""
            + " ((\"Ann\" NIL \"ann\" \"example.com\"))"
            + " ((\"Ann\" NIL \"ann\" \"example.com\"))"
            + " ((\"Ann\" NIL \"ann\" \"example.com\"))"
            + " ((NIL NIL \"akash\" \"example.com\")) NIL NIL NIL \"<m1@example.com>\")"
        await expectClean(
            selectedPrologue(store) + [
                client("a3 UID FETCH 1 (UID FLAGS RFC822.SIZE INTERNALDATE ENVELOPE)"),
                server("* 1 FETCH (UID 1 FLAGS () RFC822.SIZE \(sampleMessage.count)"
                    + " INTERNALDATE \"25-Aug-2026 09:00:05 +0000\" ENVELOPE \(envelope))"),
                server("a3 OK UID FETCH completed"),
            ], store: store)
    }

    @Test func fetchWholeBodyAsLiteral() async throws {
        let store = try makeStore(messages: [sampleMessage])
        var expected = Data("* 1 FETCH (UID 1 BODY[] {\(sampleMessage.count)}\r\n".utf8)
        expected.append(sampleMessage)
        expected.append(Data(")\r\n".utf8))
        await expectClean(
            selectedPrologue(store) + [
                client("a3 UID FETCH 1 (BODY.PEEK[])"),
                .expectClient(expected),
                server("a3 OK UID FETCH completed"),
            ], store: store)
    }

    @Test func fetchHeaderFieldsSection() async throws {
        let store = try makeStore(messages: [sampleMessage])
        let block = Data("Delivered-To: akash@example.com\r\n\r\n".utf8)
        var expected = Data(
            ("* 1 FETCH (UID 1 BODY[HEADER.FIELDS (DELIVERED-TO X-MAILSENTRY-MIRRORED)]"
                + " {\(block.count)}\r\n").utf8)
        expected.append(block)
        expected.append(Data(")\r\n".utf8))
        await expectClean(
            selectedPrologue(store) + [
                client("a3 UID FETCH 1 (BODY.PEEK[HEADER.FIELDS (DELIVERED-TO X-MAILSENTRY-MIRRORED)])"),
                .expectClient(expected),
                server("a3 OK UID FETCH completed"),
            ], store: store)
    }

    @Test func sequenceNumberFetchAndMissingUIDsAreOmitted() async throws {
        let store = try makeStore(messages: [sampleMessage, sampleMessage])
        await expectClean(
            selectedPrologue(store) + [
                client("a3 FETCH 2 (FLAGS)"),
                server("* 2 FETCH (FLAGS ())"),
                server("a3 OK FETCH completed"),
                // UID 9 doesn't exist: silently omitted, still OK.
                client("a4 UID FETCH 1,9 (UID)"),
                server("* 1 FETCH (UID 1)"),
                server("a4 OK UID FETCH completed"),
            ], store: store)
    }

    @Test func unsupportedFetchItemsAreRefused() async throws {
        let store = try makeStore(messages: [sampleMessage])
        await expectClean(
            selectedPrologue(store) + [
                client("a3 UID FETCH 1 (BODYSTRUCTURE)"),
                server("a3 BAD unsupported FETCH item: BODYSTRUCTURE"),
                client("a4 UID FETCH 1 (BODY[1.MIME])"),
                server("a4 BAD unsupported FETCH item: BODY[1.MIME]"),
            ], store: store)
    }

    // MARK: - SEARCH

    @Test func searchKeys() async throws {
        let store = try makeStore(messages: [sampleMessage, sampleMessage])
        await expectClean(
            selectedPrologue(store) + [
                client("a3 UID SEARCH ALL"),
                server("* SEARCH 1 2"),
                server("a3 OK UID SEARCH completed"),
                client("a4 UID SEARCH UID 2:*"),
                server("* SEARCH 2"),
                server("a4 OK UID SEARCH completed"),
                client("a5 UID SEARCH HEADER MESSAGE-ID <m1@example.com>"),
                server("* SEARCH 1 2"),
                server("a5 OK UID SEARCH completed"),
                client("a6 UID SEARCH SEEN"),
                server("* SEARCH"),
                server("a6 OK UID SEARCH completed"),
                client("a7 UID SEARCH FROM ann"),
                server("a7 BAD unsupported search key"),
            ], store: store)
    }

    // MARK: - Read-only and malformed input

    @Test func mutatingCommandsAreRefused() async throws {
        let store = try makeStore(messages: [sampleMessage])
        await expectClean(
            selectedPrologue(store) + [
                client("a3 APPEND INBOX {3}"),
                server("+ OK"),
                client("hi!"),
                server("a3 NO the safe mailbox is read-only"),
                client("a4 STORE 1 +FLAGS (\\Seen)"),
                server("a4 NO the safe mailbox is read-only"),
                client("a5 EXPUNGE"),
                server("a5 NO the safe mailbox is read-only"),
            ], store: store)
    }

    @Test func malformedLinesAnswerBADWithoutDying() async throws {
        let store = try makeStore()
        await expectClean([
            server(Self.greeting),
            client(""),
            server("* BAD missing command tag"),
            client("a1"),
            server("a1 BAD missing command name"),
            client("a2 FROBNICATE now"),
            server("a2 BAD unsupported command"),
            client("a3 LOGIN agent secret"),
            server("a3 \(Self.loginOK)"),
        ], store: store)
    }

    @Test func oversizedLiteralClosesTheConnection() async throws {
        let store = try makeStore()
        await expectClean([
            server(Self.greeting),
            client("a1 LOGIN {100000}"),
            server("* BAD literal too large"),
        ], store: store)
    }
}
