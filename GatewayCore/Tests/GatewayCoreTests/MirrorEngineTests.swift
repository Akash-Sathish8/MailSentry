import Foundation
import Testing
import GatepostCore
@testable import GatewayCore

/// A scripted transport drives the source inbox; the destination is the real
/// `LocalMailStore` in a temp directory, or a scripted double for failure
/// paths. Byte-exact reads from the store pin exactly what the mirror wrote.
@Suite struct MirrorEngineTests {
    // MARK: - Script helpers

    private func s(_ line: String) -> ScriptEntry { .serverSend(Data("\(line)\r\n".utf8)) }
    private func c(_ line: String) -> ScriptEntry { .expectClient(Data("\(line)\r\n".utf8)) }

    private func eml(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(
            forResource: name, withExtension: nil, subdirectory: "Fixtures/eml")
        else { throw TranscriptError.missingFixture(name) }
        return try Data(contentsOf: url)
    }

    private static let summaryAttributes =
        "(UID FLAGS RFC822.SIZE INTERNALDATE ENVELOPE BODY.PEEK[HEADER.FIELDS (DELIVERED-TO X-MAILSENTRY-MIRRORED)])"
    private static let internalDate = "24-Aug-2026 09:00:05 +0000"

    private func examinePrologue(uidValidity: Int = 7, uidNext: Int = 12) -> [ScriptEntry] {
        [
            s("* OK ready"),
            c("a1 EXAMINE \"INBOX\""),
            s("* 5 EXISTS"),
            s("* OK [UIDVALIDITY \(uidValidity)] ok"),
            s("* OK [UIDNEXT \(uidNext)] ok"),
            s("a1 OK [READ-ONLY] EXAMINE completed"),
        ]
    }

    private func logout(_ tag: String) -> [ScriptEntry] {
        [c("\(tag) LOGOUT"), s("* BYE"), s("\(tag) OK bye")]
    }

    private func envelopeLine(
        seq: Int, uid: Int, to: String, messageID: String, size: Int = 206
    ) -> String {
        let parts = to.split(separator: "@")
        return "* \(seq) FETCH (UID \(uid) FLAGS () RFC822.SIZE \(size) INTERNALDATE \"\(Self.internalDate)\" "
            + "ENVELOPE (\"Mon, 24 Aug 2026 09:00:00 +0000\" \"Hello\" ((\"Ann\" NIL \"ann\" \"example.com\")) "
            + "NIL NIL ((NIL NIL \"\(parts[0])\" \"\(parts[1])\")) NIL NIL NIL \"\(messageID)\"))"
    }

    private func bodyFetch(uid: Int, sizeTag: String, bodyTag: String, bytes: Data) -> [ScriptEntry] {
        [
            c("\(sizeTag) UID FETCH \(uid) (UID RFC822.SIZE)"),
            s("* 1 FETCH (UID \(uid) RFC822.SIZE \(bytes.count))"),
            s("\(sizeTag) OK done"),
            c("\(bodyTag) UID FETCH \(uid) (BODY.PEEK[])"),
            s("* 1 FETCH (UID \(uid) BODY[] {\(bytes.count)}"),
            .serverSend(bytes),
            s(")"),
            s("\(bodyTag) OK done"),
        ]
    }

    private func tempStore() -> MirrorStateStore {
        MirrorStateStore(
            directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("mirror-\(UUID().uuidString)", isDirectory: true))
    }

    private func tempMailStore() -> LocalMailStore {
        LocalMailStore(
            directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("safe-\(UUID().uuidString)", isDirectory: true))
    }

    /// Pre-populates the destination the way earlier cycles would have.
    private func seed(_ mail: LocalMailStore, messageIDs: [String]) throws {
        for id in messageIDs {
            _ = try mail.append(
                mailbox: "INBOX", message: Data("Message-ID: \(id)\r\n\r\nseed\r\n".utf8),
                internalDate: nil)
        }
    }

    /// Destination double for failure paths: scripted append outcomes,
    /// recorded payloads. Everything else answers empty.
    private actor ScriptedDestination: MirrorDestinationSession {
        enum Step { case ok, fail }
        private var script: [Step]
        private(set) var appended: [Data] = []

        init(script: [Step]) { self.script = script }

        func append(mailbox: String, message: Data, internalDate: String?) throws -> AppendResult {
            let step = script.isEmpty ? Step.ok : script.removeFirst()
            guard step == .ok else {
                throw IMAPError(
                    kind: .commandFailed, message: "APPEND failed", serverText: "NO quota")
            }
            appended.append(message)
            return AppendResult()
        }

        func examine(_ mailbox: String) throws -> SelectedMailbox { SelectedMailbox(name: mailbox) }
        func uidSearch(_ criteria: String) throws -> [Int] { [] }
        func fetchSummaries(uids: [Int]) throws -> [MessageSummary] { [] }
        func reset() { appended = [] }
        func logout() {}
    }

    private func makeEngine(
        source: [ScriptEntry], destination: (any MirrorDestinationSession)?,
        store: MirrorStateStore, batchLimit: Int = 50, sourceAccountIdentity: String = ""
    ) -> (MirrorEngine, ScriptedTransport) {
        let sourceTransport = ScriptedTransport(entries: source)
        let deps = MirrorEngine.Dependencies(
            sourceSession: {
                let client = IMAPClient(transport: sourceTransport)
                try await client.connect()
                return client
            },
            destinationSession: {
                guard let destination else {
                    throw IMAPError(
                        kind: .connectionClosed, message: "destination must not be opened")
                }
                return destination
            },
            destinationAddress: "notice@mailsentry.local",
            state: store,
            attribution: AddressAttribution(
                mainAddress: "akash@example.com", aliases: ["akash+shop@example.com"]),
            batchLimit: batchLimit,
            sourceAccountIdentity: sourceAccountIdentity)
        return (MirrorEngine(dependencies: deps), sourceTransport)
    }

    private func built(_ fixture: String, uid: Int) throws -> MirrorMessageBuilder.Built {
        MirrorMessageBuilder().build(
            raw: try eml(fixture), mailbox: "INBOX", uidValidity: 7, uid: uid)
    }

    private func summary(uid: Int, to: String = "akash@example.com") -> MessageSummary {
        let parts = to.split(separator: "@")
        return MessageSummary(
            uid: uid, size: 206,
            envelope: IMAPEnvelope(
                date: "Mon, 24 Aug 2026 09:00:00 +0000", subject: "Hello",
                from: [IMAPAddress(name: "Ann", mailbox: "ann", host: "example.com")],
                to: [IMAPAddress(mailbox: String(parts[0]), host: String(parts[1]))],
                messageID: "<s1a@example.com>"),
            internalDate: Self.internalDate)
    }

    // MARK: - Scenarios

    @Test func happyPathMirrorsTwoNewMessages() async throws {
        let store = tempStore()
        try store.save(MirrorState(uidValidity: 7, lastMirroredUID: 9))
        let eml1 = try eml("mirror-main.eml")
        let eml2 = try eml("mirror-main-2.eml")
        let built1 = try built("mirror-main.eml", uid: 10)
        let built2 = try built("mirror-main-2.eml", uid: 11)

        let source = examinePrologue()
            + [c("a2 UID SEARCH UID 10:*"), s("* SEARCH 10 11"), s("a2 OK done")]
            + [c("a3 UID FETCH 10,11 \(Self.summaryAttributes)"),
               s(envelopeLine(seq: 1, uid: 10, to: "akash@example.com", messageID: "<s1a@example.com>")),
               s(envelopeLine(seq: 2, uid: 11, to: "akash@example.com", messageID: "<s1b@example.com>")),
               s("a3 OK done")]
            + bodyFetch(uid: 10, sizeTag: "a4", bodyTag: "a5", bytes: eml1)
            + bodyFetch(uid: 11, sizeTag: "a6", bodyTag: "a7", bytes: eml2)
            + logout("a8")
        let mail = tempMailStore()

        let (engine, sourceTransport) = makeEngine(source: source, destination: mail, store: store)
        let outcome = await engine.runCycle()

        #expect(outcome.mirrored == 2)
        #expect(outcome.haltError == nil)
        let state = store.load()
        #expect(state?.lastMirroredUID == 11)
        #expect(state?.inFlight.isEmpty == true)
        #expect(state?.recentMessageIDs == ["<s1a@example.com>", "<s1b@example.com>"])
        #expect(state?.mirroredCount == 2)
        #expect(state?.lastError == nil)
        #expect(state?.lastCycleAt != nil)
        // Byte-exact copies land in the safe mailbox, arrival dates intact.
        #expect(try mail.uidSearch("ALL") == [1, 2])
        #expect(mail.messageData(uid: 1) == built1.data)
        #expect(mail.messageData(uid: 2) == built2.data)
        #expect(try mail.fetchSummaries(uids: [1]).first?.internalDate == Self.internalDate)
        let sourceIssues = await sourceTransport.issues()
        #expect(sourceIssues.isEmpty, "\(sourceIssues)")
    }

    @Test func nothingNewNeverDialsDestination() async throws {
        // RFC 3501 pin: `UID N:*` returns the highest existing UID even when
        // nothing is new — the client-side filter must catch it.
        let store = tempStore()
        try store.save(MirrorState(uidValidity: 7, lastMirroredUID: 11))
        let source = examinePrologue()
            + [c("a2 UID SEARCH UID 12:*"), s("* SEARCH 11"), s("a2 OK done")]
            + logout("a3")

        let (engine, sourceTransport) = makeEngine(source: source, destination: nil, store: store)
        let outcome = await engine.runCycle()

        #expect(outcome == MirrorEngine.CycleOutcome())
        #expect(store.load()?.lastMirroredUID == 11)
        let issues = await sourceTransport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func accountSwitchWipesStoreAndRebaselines() async throws {
        // Gmail pins INBOX UIDVALIDITY to 1 across accounts, so the identity
        // check is the only thing standing between an account switch and a
        // silent forever-no-op mirror (watermark above every new-account UID).
        let store = tempStore()
        try store.save(MirrorState(
            uidValidity: 7, lastMirroredUID: 9,
            sourceAccount: "old@example.com|imap.example.com"))
        let mail = tempMailStore()
        try seed(mail, messageIDs: ["<old1@example.com>", "<old2@example.com>"])
        let staleValidity = mail.loadIndex().uidValidity

        let source = examinePrologue() + logout("a2")
        let (engine, sourceTransport) = makeEngine(
            source: source, destination: mail, store: store,
            sourceAccountIdentity: "new@example.com|imap.example.com")
        let outcome = await engine.runCycle()

        #expect(outcome.haltError == nil)
        let index = mail.loadIndex()
        #expect(index.uidValidity > staleValidity)
        // Only the reset notice survives; the old account's copies are gone.
        #expect(index.messages.count == 1)
        let notice = try #require(mail.messageData(uid: index.messages[0].uid))
        #expect(String(decoding: notice, as: UTF8.self).contains("gateway account changed"))
        let state = try #require(store.load())
        #expect(state.sourceAccount == "new@example.com|imap.example.com")
        #expect(state.uidValidity == 7)
        #expect(state.lastMirroredUID == 11)
        #expect(state.mirroredCount == 0)
        #expect(state.recentMessageIDs.isEmpty)
        let issues = await sourceTransport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func unrecordedIdentityOnExistingStateIsTreatedAsSwitched() async throws {
        // State written by a build that predates sourceAccount: we cannot
        // prove the copies belong to the configured account, so reset.
        let store = tempStore()
        try store.save(MirrorState(uidValidity: 7, lastMirroredUID: 9))
        let mail = tempMailStore()
        try seed(mail, messageIDs: ["<old1@example.com>"])

        let source = examinePrologue() + logout("a2")
        let (engine, sourceTransport) = makeEngine(
            source: source, destination: mail, store: store,
            sourceAccountIdentity: "demo@example.com|imap.example.com")
        _ = await engine.runCycle()

        #expect(mail.loadIndex().messages.count == 1)  // the notice only
        let state = try #require(store.load())
        #expect(state.sourceAccount == "demo@example.com|imap.example.com")
        #expect(state.lastMirroredUID == 11)
        let issues = await sourceTransport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func sameAccountNeverResets() async throws {
        let store = tempStore()
        try store.save(MirrorState(
            uidValidity: 7, lastMirroredUID: 11,
            sourceAccount: "akash@example.com|imap.example.com"))
        let mail = tempMailStore()
        try seed(mail, messageIDs: ["<keep@example.com>"])
        let validity = mail.loadIndex().uidValidity

        let source = examinePrologue()
            + [c("a2 UID SEARCH UID 12:*"), s("* SEARCH 11"), s("a2 OK done")]
            + logout("a3")
        let (engine, sourceTransport) = makeEngine(
            source: source, destination: mail, store: store,
            sourceAccountIdentity: "akash@example.com|imap.example.com")
        let outcome = await engine.runCycle()

        #expect(outcome == MirrorEngine.CycleOutcome())
        let index = mail.loadIndex()
        #expect(index.messages.count == 1)
        #expect(index.uidValidity == validity)
        #expect(store.load()?.lastMirroredUID == 11)
        let issues = await sourceTransport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func firstRunRecordsTheAccountIdentity() async throws {
        let store = tempStore()
        let source = examinePrologue() + logout("a2")
        let (engine, sourceTransport) = makeEngine(
            source: source, destination: nil, store: store,
            sourceAccountIdentity: "demo@example.com|imap.example.com")
        _ = await engine.runCycle()

        let state = try #require(store.load())
        #expect(state.sourceAccount == "demo@example.com|imap.example.com")
        #expect(state.lastMirroredUID == 11)
        let issues = await sourceTransport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func aliasMailIsKeptPrivateAndCounted() async throws {
        let store = tempStore()
        try store.save(MirrorState(uidValidity: 7, lastMirroredUID: 9))
        let eml2 = try eml("mirror-main-2.eml")
        let built2 = try built("mirror-main-2.eml", uid: 11)

        let source = examinePrologue()
            + [c("a2 UID SEARCH UID 10:*"), s("* SEARCH 10 11"), s("a2 OK done")]
            + [c("a3 UID FETCH 10,11 \(Self.summaryAttributes)"),
               s(envelopeLine(seq: 1, uid: 10, to: "akash+shop@example.com", messageID: "<p1@example.com>")),
               s(envelopeLine(seq: 2, uid: 11, to: "akash@example.com", messageID: "<s1b@example.com>")),
               s("a3 OK done")]
            + bodyFetch(uid: 11, sizeTag: "a4", bodyTag: "a5", bytes: eml2)
            + logout("a6")
        let mail = tempMailStore()

        let (engine, sourceTransport) = makeEngine(source: source, destination: mail, store: store)
        let outcome = await engine.runCycle()

        #expect(outcome.keptPrivate == 1)
        #expect(outcome.mirrored == 1)
        let state = store.load()
        #expect(state?.privateCounts["akash+shop@example.com"] == 1)
        #expect(state?.lastMirroredUID == 11)
        // Only the attributed message reached the safe mailbox.
        #expect(try mail.uidSearch("ALL") == [1])
        #expect(mail.messageData(uid: 1) == built2.data)
        let sourceIssues = await sourceTransport.issues()
        #expect(sourceIssues.isEmpty, "\(sourceIssues)")
    }

    @Test func crashRecoverySkipsAlreadyDeliveredMessage() async throws {
        let store = tempStore()
        try store.save(MirrorState(
            uidValidity: 7, lastMirroredUID: 9,
            inFlight: [MirrorState.InFlight(uid: 10, messageID: "<s1a@example.com>")]))

        let source = examinePrologue()
            + [c("a2 UID SEARCH UID 11:*"), s("* SEARCH 10"), s("a2 OK done")]
            + logout("a3")
        let mail = tempMailStore()
        try seed(mail, messageIDs: [
            "<old@example.com>", "<older@example.com>", "<s1a@example.com>",
        ])

        let (engine, sourceTransport) = makeEngine(source: source, destination: mail, store: store)
        let outcome = await engine.runCycle()

        // Delivered before the crash: advance past it, never re-APPEND.
        #expect(outcome.skipped == 1)
        #expect(outcome.mirrored == 0)
        let state = store.load()
        #expect(state?.lastMirroredUID == 10)
        #expect(state?.inFlight.isEmpty == true)
        #expect(state?.recentMessageIDs.contains("<s1a@example.com>") == true)
        #expect(try mail.uidSearch("ALL").count == 3)
        let sourceIssues = await sourceTransport.issues()
        #expect(sourceIssues.isEmpty, "\(sourceIssues)")
    }

    @Test func crashRecoveryReMirrorsUndeliveredMessage() async throws {
        let store = tempStore()
        try store.save(MirrorState(
            uidValidity: 7, lastMirroredUID: 9,
            inFlight: [MirrorState.InFlight(uid: 10, messageID: "<s1a@example.com>")]))
        let eml1 = try eml("mirror-main.eml")
        let built1 = try built("mirror-main.eml", uid: 10)

        let source = examinePrologue()
            + [c("a2 UID SEARCH UID 10:*"), s("* SEARCH 10"), s("a2 OK done")]
            + [c("a3 UID FETCH 10 \(Self.summaryAttributes)"),
               s(envelopeLine(seq: 1, uid: 10, to: "akash@example.com", messageID: "<s1a@example.com>")),
               s("a3 OK done")]
            + bodyFetch(uid: 10, sizeTag: "a4", bodyTag: "a5", bytes: eml1)
            + logout("a6")
        let mail = tempMailStore()
        try seed(mail, messageIDs: ["<other@example.com>"])

        let (engine, sourceTransport) = makeEngine(source: source, destination: mail, store: store)
        let outcome = await engine.runCycle()

        // Not delivered before the crash: exactly one new copy, no gap.
        #expect(outcome.mirrored == 1)
        #expect(store.load()?.lastMirroredUID == 10)
        #expect(try mail.uidSearch("ALL") == [1, 2])
        #expect(mail.messageData(uid: 2) == built1.data)
        let sourceIssues = await sourceTransport.issues()
        #expect(sourceIssues.isEmpty, "\(sourceIssues)")
    }

    @Test func uidValidityResetAppendsNoticeOnly() async throws {
        let store = tempStore()
        try store.save(MirrorState(
            uidValidity: 6, lastMirroredUID: 9, recentMessageIDs: ["<s1a@example.com>"]))

        let source = examinePrologue(uidValidity: 7) + logout("a2")
        let mail = tempMailStore()

        let (engine, sourceTransport) = makeEngine(source: source, destination: mail, store: store)
        let outcome = await engine.runCycle()

        #expect(outcome.haltError == nil)
        let state = store.load()
        #expect(state?.uidValidity == 7)
        #expect(state?.lastMirroredUID == 11)
        // Exactly one message: the notice, no mass re-mirror.
        #expect(try mail.uidSearch("ALL") == [1])
        let notice = String(decoding: mail.messageData(uid: 1) ?? Data(), as: UTF8.self)
        #expect(notice.contains("mailbox history was reset"))
        let sourceIssues = await sourceTransport.issues()
        #expect(sourceIssues.isEmpty, "\(sourceIssues)")
    }

    @Test func appendFailureRetriesThenStubs() async throws {
        let store = tempStore()
        try store.save(MirrorState(uidValidity: 7, lastMirroredUID: 9))
        let eml1 = try eml("mirror-main.eml")
        let stub = MirrorMessageBuilder().stub(
            reason: .appendFailed, summary: summary(uid: 10),
            mailbox: "INBOX", uidValidity: 7, uid: 10)

        let source = examinePrologue()
            + [c("a2 UID SEARCH UID 10:*"), s("* SEARCH 10"), s("a2 OK done")]
            + [c("a3 UID FETCH 10 \(Self.summaryAttributes)"),
               s(envelopeLine(seq: 1, uid: 10, to: "akash@example.com", messageID: "<s1a@example.com>")),
               s("a3 OK done")]
            + bodyFetch(uid: 10, sizeTag: "a4", bodyTag: "a5", bytes: eml1)
            + logout("a6")
        // Two append failures (initial + retry), then the stub lands.
        let fake = ScriptedDestination(script: [.fail, .fail, .ok])

        let (engine, sourceTransport) = makeEngine(source: source, destination: fake, store: store)
        let outcome = await engine.runCycle()

        #expect(outcome.stubs == 1)
        #expect(outcome.haltError == nil)
        let state = store.load()
        #expect(state?.lastMirroredUID == 10)
        #expect(state?.stubCount == 1)
        let appended = await fake.appended
        #expect(appended == [stub.data])
        let sourceIssues = await sourceTransport.issues()
        #expect(sourceIssues.isEmpty, "\(sourceIssues)")
    }

    @Test func persistentAppendFailureHaltsWithJournalIntact() async throws {
        let store = tempStore()
        try store.save(MirrorState(uidValidity: 7, lastMirroredUID: 9))
        let eml1 = try eml("mirror-main.eml")

        let source = examinePrologue()
            + [c("a2 UID SEARCH UID 10:*"), s("* SEARCH 10"), s("a2 OK done")]
            + [c("a3 UID FETCH 10 \(Self.summaryAttributes)"),
               s(envelopeLine(seq: 1, uid: 10, to: "akash@example.com", messageID: "<s1a@example.com>")),
               s("a3 OK done")]
            + bodyFetch(uid: 10, sizeTag: "a4", bodyTag: "a5", bytes: eml1)
            + logout("a6")
        // Initial, retry, AND the stub all fail — nothing left to try.
        let fake = ScriptedDestination(script: [.fail, .fail, .fail])

        let (engine, sourceTransport) = makeEngine(source: source, destination: fake, store: store)
        let outcome = await engine.runCycle()

        // Halt: watermark frozen, journal kept so the next cycle dedups —
        // the append may have half-landed before the failure.
        #expect(outcome.haltError != nil)
        let state = store.load()
        #expect(state?.lastMirroredUID == 9)
        #expect(state?.inFlight.map(\.uid) == [10])
        #expect(state?.lastError != nil)
        let sourceIssues = await sourceTransport.issues()
        #expect(sourceIssues.isEmpty, "\(sourceIssues)")
    }

    @Test func mirrorHeaderLoopGuardSkipsWithoutBodyFetch() async throws {
        let store = tempStore()
        try store.save(MirrorState(uidValidity: 7, lastMirroredUID: 9))
        let headerBlock = "X-MailSentry-Mirrored: INBOX/1:1\r\n"

        let source = examinePrologue()
            + [c("a2 UID SEARCH UID 10:*"), s("* SEARCH 10"), s("a2 OK done")]
            + [c("a3 UID FETCH 10 \(Self.summaryAttributes)"),
               s("* 1 FETCH (UID 10 FLAGS () RFC822.SIZE 206 ENVELOPE (NIL \"Hi\" NIL NIL NIL ((NIL NIL \"akash\" \"example.com\")) NIL NIL NIL \"<loop@example.com>\") BODY[HEADER.FIELDS (DELIVERED-TO X-MAILSENTRY-MIRRORED)] {\(headerBlock.utf8.count)}"),
               .serverSend(Data(headerBlock.utf8)),
               s(")"),
               s("a3 OK done")]
            + logout("a4")

        let (engine, sourceTransport) = makeEngine(source: source, destination: nil, store: store)
        let outcome = await engine.runCycle()

        #expect(outcome.skipped == 1)
        #expect(outcome.haltError == nil)
        #expect(store.load()?.lastMirroredUID == 10)
        let issues = await sourceTransport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func recentMessageIDSkipsDuplicate() async throws {
        let store = tempStore()
        try store.save(MirrorState(
            uidValidity: 7, lastMirroredUID: 9, recentMessageIDs: ["<s1a@example.com>"]))

        let source = examinePrologue()
            + [c("a2 UID SEARCH UID 10:*"), s("* SEARCH 10"), s("a2 OK done")]
            + [c("a3 UID FETCH 10 \(Self.summaryAttributes)"),
               s(envelopeLine(seq: 1, uid: 10, to: "akash@example.com", messageID: "<s1a@example.com>")),
               s("a3 OK done")]
            + logout("a4")

        let (engine, sourceTransport) = makeEngine(source: source, destination: nil, store: store)
        let outcome = await engine.runCycle()

        #expect(outcome.skipped == 1)
        #expect(outcome.haltError == nil)
        #expect(store.load()?.lastMirroredUID == 10)
        let issues = await sourceTransport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func batchCapBoundsOneCycle() async throws {
        let store = tempStore()
        try store.save(MirrorState(uidValidity: 7, lastMirroredUID: 9))
        let eml1 = try eml("mirror-main.eml")
        let eml2 = try eml("mirror-main-2.eml")
        let built1 = try built("mirror-main.eml", uid: 10)
        let built2 = try built("mirror-main-2.eml", uid: 11)

        let source = examinePrologue(uidNext: 20)
            + [c("a2 UID SEARCH UID 10:*"), s("* SEARCH 10 11 12 13"), s("a2 OK done")]
            + [c("a3 UID FETCH 10,11 \(Self.summaryAttributes)"),
               s(envelopeLine(seq: 1, uid: 10, to: "akash@example.com", messageID: "<s1a@example.com>")),
               s(envelopeLine(seq: 2, uid: 11, to: "akash@example.com", messageID: "<s1b@example.com>")),
               s("a3 OK done")]
            + bodyFetch(uid: 10, sizeTag: "a4", bodyTag: "a5", bytes: eml1)
            + bodyFetch(uid: 11, sizeTag: "a6", bodyTag: "a7", bytes: eml2)
            + logout("a8")
        let mail = tempMailStore()

        let (engine, sourceTransport) = makeEngine(
            source: source, destination: mail, store: store, batchLimit: 2)
        let outcome = await engine.runCycle()

        // 12 and 13 wait for the next cycle.
        #expect(outcome.mirrored == 2)
        #expect(store.load()?.lastMirroredUID == 11)
        #expect(try mail.uidSearch("ALL") == [1, 2])
        #expect(mail.messageData(uid: 1) == built1.data)
        #expect(mail.messageData(uid: 2) == built2.data)
        let sourceIssues = await sourceTransport.issues()
        #expect(sourceIssues.isEmpty, "\(sourceIssues)")
    }

    @Test func oversizeMessageBecomesStubWithoutBodyFetch() async throws {
        let store = tempStore()
        try store.save(MirrorState(uidValidity: 7, lastMirroredUID: 9))
        var oversize = summary(uid: 10)
        oversize.size = 20_000_000
        let stub = MirrorMessageBuilder().stub(
            reason: .oversize(sizeBytes: 20_000_000), summary: oversize,
            mailbox: "INBOX", uidValidity: 7, uid: 10)

        let source = examinePrologue()
            + [c("a2 UID SEARCH UID 10:*"), s("* SEARCH 10"), s("a2 OK done")]
            + [c("a3 UID FETCH 10 \(Self.summaryAttributes)"),
               s(envelopeLine(seq: 1, uid: 10, to: "akash@example.com",
                              messageID: "<s1a@example.com>", size: 20_000_000)),
               s("a3 OK done")]
            + [c("a4 UID FETCH 10 (UID RFC822.SIZE)"),
               s("* 1 FETCH (UID 10 RFC822.SIZE 20000000)"),
               s("a4 OK done")]
            + logout("a5")
        let mail = tempMailStore()

        let (engine, sourceTransport) = makeEngine(source: source, destination: mail, store: store)
        let outcome = await engine.runCycle()

        #expect(outcome.stubs == 1)
        #expect(outcome.haltError == nil)
        #expect(store.load()?.stubCount == 1)
        #expect(store.load()?.lastMirroredUID == 10)
        #expect(try mail.uidSearch("ALL") == [1])
        #expect(mail.messageData(uid: 1) == stub.data)
        let sourceIssues = await sourceTransport.issues()
        #expect(sourceIssues.isEmpty, "\(sourceIssues)")
    }

    @Test func firstRunRecordsBaselineAndMirrorsNothing() async throws {
        let store = tempStore()
        let source = examinePrologue() + logout("a2")

        let (engine, sourceTransport) = makeEngine(source: source, destination: nil, store: store)
        let outcome = await engine.runCycle()

        #expect(outcome == MirrorEngine.CycleOutcome())
        let state = store.load()
        #expect(state?.uidValidity == 7)
        #expect(state?.lastMirroredUID == 11)
        let issues = await sourceTransport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }
}

@Suite struct MirrorStateTests {
    @Test func roundTripsThroughStore() throws {
        let store = MirrorStateStore(
            directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("state-\(UUID().uuidString)", isDirectory: true))
        var state = MirrorState(uidValidity: 7, lastMirroredUID: 42)
        state.privateCounts["a@example.com"] = 3
        state.inFlight = [MirrorState.InFlight(uid: 43, messageID: "<x@example.com>")]
        try store.save(state)
        let loaded = store.load()
        #expect(loaded?.uidValidity == 7)
        #expect(loaded?.lastMirroredUID == 42)
        #expect(loaded?.privateCounts["a@example.com"] == 3)
        #expect(loaded?.inFlight == state.inFlight)
    }

    @Test func corruptFileLoadsAsNil() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("state-\(UUID().uuidString)", isDirectory: true)
        let store = MirrorStateStore(directory: directory)
        try Data("not json{".utf8).write(to: store.fileURL)
        #expect(store.load() == nil)
    }

    @Test func minimalJSONDecodesWithDefaults() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("state-\(UUID().uuidString)", isDirectory: true)
        let store = MirrorStateStore(directory: directory)
        try Data("{}".utf8).write(to: store.fileURL)
        let state = store.load()
        #expect(state != nil)
        #expect(state?.lastMirroredUID == nil)
        #expect(state?.mirroredCount == 0)
    }
}
