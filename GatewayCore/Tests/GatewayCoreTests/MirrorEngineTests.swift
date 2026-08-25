import Foundation
import Testing
import GatepostCore
@testable import GatewayCore

/// Two scripted transports drive every scenario: the source inbox and the
/// safe-mailbox destination. Byte-exact expectations on the destination pin
/// exactly what the mirror uploads.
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

    private func appendExchange(
        tag: String, message: Data, internalDate: String?, reply: String
    ) -> [ScriptEntry] {
        let chunks = IMAPCommandEncoder.append(
            tag: tag, mailbox: "INBOX", internalDate: internalDate, message: message)
        return [.expectClient(chunks[0]), s("+ go"), .expectClient(chunks[1]), s("\(tag) \(reply)")]
    }

    private func tempStore() -> MirrorStateStore {
        MirrorStateStore(
            directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("mirror-\(UUID().uuidString)", isDirectory: true))
    }

    private func makeEngine(
        source: [ScriptEntry], destination: [ScriptEntry]?, store: MirrorStateStore,
        batchLimit: Int = 50
    ) -> (MirrorEngine, ScriptedTransport, ScriptedTransport?) {
        let sourceTransport = ScriptedTransport(entries: source)
        let destTransport = destination.map { ScriptedTransport(entries: $0) }
        let deps = MirrorEngine.Dependencies(
            sourceSession: {
                let client = IMAPClient(transport: sourceTransport)
                try await client.connect()
                return client
            },
            destinationSession: {
                guard let destTransport else {
                    throw IMAPError(kind: .connectionClosed, message: "destination must not be dialed")
                }
                let client = IMAPClient(transport: destTransport)
                try await client.connect()
                return client
            },
            destinationAddress: "safe@example.com",
            state: store,
            attribution: AddressAttribution(
                mainAddress: "akash@example.com", aliases: ["akash+shop@example.com"]),
            batchLimit: batchLimit)
        return (MirrorEngine(dependencies: deps), sourceTransport, destTransport)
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
        let destination = [s("* OK ready")]
            + appendExchange(tag: "a1", message: built1.data, internalDate: Self.internalDate,
                             reply: "OK [APPENDUID 55 1] done")
            + appendExchange(tag: "a2", message: built2.data, internalDate: Self.internalDate,
                             reply: "OK done")
            + logout("a3")

        let (engine, sourceTransport, destTransport) = makeEngine(
            source: source, destination: destination, store: store)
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
        let sourceIssues = await sourceTransport.issues()
        let destIssues = await destTransport!.issues()
        #expect(sourceIssues.isEmpty, "\(sourceIssues)")
        #expect(destIssues.isEmpty, "\(destIssues)")
    }

    @Test func nothingNewNeverDialsDestination() async throws {
        // RFC 3501 pin: `UID N:*` returns the highest existing UID even when
        // nothing is new — the client-side filter must catch it.
        let store = tempStore()
        try store.save(MirrorState(uidValidity: 7, lastMirroredUID: 11))
        let source = examinePrologue()
            + [c("a2 UID SEARCH UID 12:*"), s("* SEARCH 11"), s("a2 OK done")]
            + logout("a3")

        let (engine, sourceTransport, _) = makeEngine(source: source, destination: nil, store: store)
        let outcome = await engine.runCycle()

        #expect(outcome == MirrorEngine.CycleOutcome())
        #expect(store.load()?.lastMirroredUID == 11)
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
        let destination = [s("* OK ready")]
            + appendExchange(tag: "a1", message: built2.data, internalDate: Self.internalDate,
                             reply: "OK done")
            + logout("a2")

        let (engine, sourceTransport, destTransport) = makeEngine(
            source: source, destination: destination, store: store)
        let outcome = await engine.runCycle()

        #expect(outcome.keptPrivate == 1)
        #expect(outcome.mirrored == 1)
        let state = store.load()
        #expect(state?.privateCounts["akash+shop@example.com"] == 1)
        #expect(state?.lastMirroredUID == 11)
        let sourceIssues = await sourceTransport.issues()
        let destIssues = await destTransport!.issues()
        #expect(sourceIssues.isEmpty, "\(sourceIssues)")
        #expect(destIssues.isEmpty, "\(destIssues)")
    }

    @Test func crashRecoverySkipsAlreadyDeliveredMessage() async throws {
        let store = tempStore()
        try store.save(MirrorState(
            uidValidity: 7, lastMirroredUID: 9,
            inFlight: [MirrorState.InFlight(uid: 10, messageID: "<s1a@example.com>")]))

        let source = examinePrologue()
            + [c("a2 UID SEARCH UID 11:*"), s("* SEARCH 10"), s("a2 OK done")]
            + logout("a3")
        let destination: [ScriptEntry] = [
            s("* OK ready"),
            c("a1 EXAMINE \"INBOX\""),
            s("* 3 EXISTS"),
            s("* OK [UIDVALIDITY 55] ok"),
            s("a1 OK [READ-ONLY] EXAMINE completed"),
            c("a2 UID SEARCH ALL"),
            s("* SEARCH 1 2 3"),
            s("a2 OK done"),
            c("a3 UID FETCH 1,2,3 \(Self.summaryAttributes)"),
            s("* 1 FETCH (UID 1 ENVELOPE (NIL NIL NIL NIL NIL NIL NIL NIL NIL \"<old@example.com>\"))"),
            s("* 2 FETCH (UID 2 ENVELOPE (NIL NIL NIL NIL NIL NIL NIL NIL NIL \"<older@example.com>\"))"),
            s("* 3 FETCH (UID 3 ENVELOPE (NIL NIL NIL NIL NIL NIL NIL NIL NIL \"<s1a@example.com>\"))"),
            s("a3 OK done"),
        ] + logout("a4")

        let (engine, sourceTransport, destTransport) = makeEngine(
            source: source, destination: destination, store: store)
        let outcome = await engine.runCycle()

        // Delivered before the crash: advance past it, never re-APPEND.
        #expect(outcome.skipped == 1)
        #expect(outcome.mirrored == 0)
        let state = store.load()
        #expect(state?.lastMirroredUID == 10)
        #expect(state?.inFlight.isEmpty == true)
        #expect(state?.recentMessageIDs.contains("<s1a@example.com>") == true)
        let sourceIssues = await sourceTransport.issues()
        let destIssues = await destTransport!.issues()
        #expect(sourceIssues.isEmpty, "\(sourceIssues)")
        #expect(destIssues.isEmpty, "\(destIssues)")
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
        let destination: [ScriptEntry] = [
            s("* OK ready"),
            c("a1 EXAMINE \"INBOX\""),
            s("* 1 EXISTS"),
            s("* OK [UIDVALIDITY 55] ok"),
            s("a1 OK [READ-ONLY] EXAMINE completed"),
            c("a2 UID SEARCH ALL"),
            s("* SEARCH 1"),
            s("a2 OK done"),
            c("a3 UID FETCH 1 \(Self.summaryAttributes)"),
            s("* 1 FETCH (UID 1 ENVELOPE (NIL NIL NIL NIL NIL NIL NIL NIL NIL \"<other@example.com>\"))"),
            s("a3 OK done"),
        ]
            + appendExchange(tag: "a4", message: built1.data, internalDate: Self.internalDate,
                             reply: "OK done")
            + logout("a5")

        let (engine, sourceTransport, destTransport) = makeEngine(
            source: source, destination: destination, store: store)
        let outcome = await engine.runCycle()

        // Not delivered before the crash: exactly one APPEND, no gap.
        #expect(outcome.mirrored == 1)
        #expect(store.load()?.lastMirroredUID == 10)
        let sourceIssues = await sourceTransport.issues()
        let destIssues = await destTransport!.issues()
        #expect(sourceIssues.isEmpty, "\(sourceIssues)")
        #expect(destIssues.isEmpty, "\(destIssues)")
    }

    @Test func uidValidityResetAppendsNoticeOnly() async throws {
        let store = tempStore()
        try store.save(MirrorState(
            uidValidity: 6, lastMirroredUID: 9, recentMessageIDs: ["<s1a@example.com>"]))

        let source = examinePrologue(uidValidity: 7) + logout("a2")
        // The notice carries a fresh Date/Message-ID, so byte-matching is
        // impossible — record frames instead and assert on content.
        let destTransport = InMemoryTransport(chunks: [
            Data("* OK ready\r\n".utf8),
            Data("+ go\r\n".utf8),
            Data("a1 OK done\r\n".utf8),
            Data("* BYE\r\na2 OK bye\r\n".utf8),
        ])

        let store2 = store
        let sourceTransport = ScriptedTransport(entries: source)
        let deps = MirrorEngine.Dependencies(
            sourceSession: {
                let client = IMAPClient(transport: sourceTransport)
                try await client.connect()
                return client
            },
            destinationSession: {
                let client = IMAPClient(transport: destTransport)
                try await client.connect()
                return client
            },
            destinationAddress: "safe@example.com",
            state: store2,
            attribution: AddressAttribution(mainAddress: "akash@example.com"))
        let outcome = await MirrorEngine(dependencies: deps).runCycle()

        #expect(outcome.haltError == nil)
        let state = store.load()
        #expect(state?.uidValidity == 7)
        #expect(state?.lastMirroredUID == 11)
        let sent = await destTransport.sentFrames().map { String(decoding: $0, as: UTF8.self) }
        #expect(sent.contains { $0.contains("APPEND \"INBOX\"") })
        #expect(sent.contains { $0.contains("mailbox history was reset") })
        let sourceIssues = await sourceTransport.issues()
        #expect(sourceIssues.isEmpty, "\(sourceIssues)")
    }

    @Test func appendFailureRetriesThenStubs() async throws {
        let store = tempStore()
        try store.save(MirrorState(uidValidity: 7, lastMirroredUID: 9))
        let eml1 = try eml("mirror-main.eml")
        let built1 = try built("mirror-main.eml", uid: 10)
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
        let destination = [s("* OK ready")]
            + appendExchange(tag: "a1", message: built1.data, internalDate: Self.internalDate,
                             reply: "NO quota exceeded")
            + appendExchange(tag: "a2", message: built1.data, internalDate: Self.internalDate,
                             reply: "NO quota exceeded")
            + appendExchange(tag: "a3", message: stub.data, internalDate: nil, reply: "OK done")
            + logout("a4")

        let (engine, sourceTransport, destTransport) = makeEngine(
            source: source, destination: destination, store: store)
        let outcome = await engine.runCycle()

        #expect(outcome.stubs == 1)
        #expect(outcome.haltError == nil)
        let state = store.load()
        #expect(state?.lastMirroredUID == 10)
        #expect(state?.stubCount == 1)
        let sourceIssues = await sourceTransport.issues()
        let destIssues = await destTransport!.issues()
        #expect(sourceIssues.isEmpty, "\(sourceIssues)")
        #expect(destIssues.isEmpty, "\(destIssues)")
    }

    @Test func connectionDropMidAppendHaltsWithJournalIntact() async throws {
        let store = tempStore()
        try store.save(MirrorState(uidValidity: 7, lastMirroredUID: 9))
        let eml1 = try eml("mirror-main.eml")
        let built1 = try built("mirror-main.eml", uid: 10)
        let chunks = IMAPCommandEncoder.append(
            tag: "a1", mailbox: "INBOX", internalDate: Self.internalDate, message: built1.data)

        let source = examinePrologue()
            + [c("a2 UID SEARCH UID 10:*"), s("* SEARCH 10"), s("a2 OK done")]
            + [c("a3 UID FETCH 10 \(Self.summaryAttributes)"),
               s(envelopeLine(seq: 1, uid: 10, to: "akash@example.com", messageID: "<s1a@example.com>")),
               s("a3 OK done")]
            + bodyFetch(uid: 10, sizeTag: "a4", bodyTag: "a5", bytes: eml1)
            + logout("a6")
        let destination: [ScriptEntry] = [
            s("* OK ready"),
            .expectClient(chunks[0]),
            s("+ go"),
            .expectClient(chunks[1]),
            .drop,
        ]

        let (engine, sourceTransport, _) = makeEngine(
            source: source, destination: destination, store: store)
        let outcome = await engine.runCycle()

        // Halt: watermark frozen, journal kept so the next cycle dedups —
        // the APPEND may have landed server-side before the drop.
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

        let (engine, sourceTransport, _) = makeEngine(source: source, destination: nil, store: store)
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

        let (engine, sourceTransport, _) = makeEngine(source: source, destination: nil, store: store)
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
        let destination = [s("* OK ready")]
            + appendExchange(tag: "a1", message: built1.data, internalDate: Self.internalDate,
                             reply: "OK done")
            + appendExchange(tag: "a2", message: built2.data, internalDate: Self.internalDate,
                             reply: "OK done")
            + logout("a3")

        let (engine, sourceTransport, destTransport) = makeEngine(
            source: source, destination: destination, store: store, batchLimit: 2)
        let outcome = await engine.runCycle()

        // 12 and 13 wait for the next cycle.
        #expect(outcome.mirrored == 2)
        #expect(store.load()?.lastMirroredUID == 11)
        let sourceIssues = await sourceTransport.issues()
        let destIssues = await destTransport!.issues()
        #expect(sourceIssues.isEmpty, "\(sourceIssues)")
        #expect(destIssues.isEmpty, "\(destIssues)")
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
        let destination = [s("* OK ready")]
            + appendExchange(tag: "a1", message: stub.data, internalDate: Self.internalDate,
                             reply: "OK done")
            + logout("a2")

        let (engine, sourceTransport, destTransport) = makeEngine(
            source: source, destination: destination, store: store)
        let outcome = await engine.runCycle()

        #expect(outcome.stubs == 1)
        #expect(outcome.haltError == nil)
        #expect(store.load()?.stubCount == 1)
        #expect(store.load()?.lastMirroredUID == 10)
        let sourceIssues = await sourceTransport.issues()
        let destIssues = await destTransport!.issues()
        #expect(sourceIssues.isEmpty, "\(sourceIssues)")
        #expect(destIssues.isEmpty, "\(destIssues)")
    }

    @Test func firstRunRecordsBaselineAndMirrorsNothing() async throws {
        let store = tempStore()
        let source = examinePrologue() + logout("a2")

        let (engine, sourceTransport, _) = makeEngine(source: source, destination: nil, store: store)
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
