import Foundation
import Testing
import GatepostCore
@testable import GatewayCore

private func makeSMTP(_ transcript: String) throws -> (SMTPClient, ScriptedTransport) {
    let transport = ScriptedTransport(
        entries: try loadTranscript(transcript, subdirectory: "Fixtures/smtp"))
    return (SMTPClient(transport: transport), transport)
}

@Suite struct SMTPClientTests {
    @Test func submitHappyPathWithDotStuffing() async throws {
        let (client, transport) = try makeSMTP("001-submit-ok.transcript")
        try await client.connect()
        let capabilities = try await client.ehlo()
        #expect(capabilities.contains { $0.contains("AUTH") })
        try await client.authenticate(username: "akash@example.com", password: "swordfish")
        try await client.send(
            from: "akash@example.com", to: ["bob@example.com"],
            messageData: Data("Subject: Hi\r\n\r\nBody line\r\n.dotted line\r\n".utf8))
        await client.quit()
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func authFallsBackToLogin() async throws {
        let (client, transport) = try makeSMTP("002-auth-login-fallback.transcript")
        try await client.connect()
        _ = try await client.ehlo()
        try await client.authenticate(username: "akash@example.com", password: "swordfish")
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func rejectedRecipientNamesTheAddress() async throws {
        let (client, transport) = try makeSMTP("003-rcpt-rejected.transcript")
        try await client.connect()
        _ = try await client.ehlo()
        try await client.authenticate(username: "akash@example.com", password: "swordfish")
        do {
            try await client.send(
                from: "akash@example.com", to: ["bad@example.com"], messageData: Data())
            Issue.record("send should have thrown")
        } catch let error as SMTPError {
            #expect(error.phase == .rcptTo)
            #expect(error.message.contains("bad@example.com"))
        }
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func dropAfterDataIsStructuredError() async throws {
        let (client, _) = try makeSMTP("004-drop-mid-data.transcript")
        try await client.connect()
        _ = try await client.ehlo()
        do {
            try await client.send(
                from: "akash@example.com", to: ["bob@example.com"],
                messageData: Data("X\r\n".utf8))
            Issue.record("send should have thrown")
        } catch let error as SMTPError {
            #expect(error.phase == .body)
            #expect(error.message.contains("closed"))
        }
    }
}

@Suite struct RFC5322BuilderTests {
    let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)

    private func build(
        subject: String = "Hello", body: String = "Line one.\nLine two.",
        to: [String] = ["bob@example.com"]
    ) throws -> Data {
        try RFC5322Builder.build(
            OutgoingMessage(
                fromDisplayName: "Akash", fromAddress: "akash@example.com", to: to,
                subject: subject, bodyText: body, date: fixedDate,
                messageID: "<fixed-id@mailsentry.local>"))
    }

    @Test func roundTripsThroughTheMIMEParser() throws {
        let body = "Café line with ünïcode.\nSecond line ends with space \nThird."
        let parsed = MIMEParser().parse(try build(subject: "Résumé привет", body: body))
        #expect(parsed.root.decodedHeaderValue(named: "Subject") == "Résumé привет")
        #expect(parsed.root.decodedHeaderValue(named: "From")?.contains("akash@example.com") == true)
        let decoded = parsed.textLeaves().first?.part.decodedText?
            .replacingOccurrences(of: "\r\n", with: "\n")
        #expect(decoded == body)
    }

    @Test func headerInjectionAttemptsAreNeutralized() throws {
        let bytes = try build(subject: "Hi\r\nBcc: evil@example.com\r\nX-Evil: 1")
        let text = String(decoding: bytes, as: UTF8.self)
        for line in text.components(separatedBy: "\r\n") {
            #expect(!line.hasPrefix("Bcc:"))
            #expect(!line.hasPrefix("X-Evil:"))
        }
        // The stripped text survives inside the subject value, inert.
        let parsed = MIMEParser().parse(bytes)
        #expect(parsed.root.decodedHeaderValue(named: "Subject")?.contains("evil@example.com") == true)
    }

    @Test func invalidAddressesThrow() {
        #expect(throws: RFC5322Builder.BuildError.self) {
            _ = try RFC5322Builder.validatedAddress("bob@example.com\r\nRCPT TO:<x@y.invalid>")
        }
        #expect(throws: RFC5322Builder.BuildError.self) {
            _ = try RFC5322Builder.validatedAddress("no-at-sign")
        }
        #expect(throws: RFC5322Builder.BuildError.self) {
            _ = try RFC5322Builder.validatedAddress("a@b")  // no dot in domain
        }
        #expect(try! RFC5322Builder.validatedAddress(" bob@example.com ") == "bob@example.com")
    }

    @Test func quotedPrintableRoundTripsAgainstTheDecoder() throws {
        let body = String(repeating: "long line with = signs and ünïcode ", count: 8)
        let parsed = MIMEParser().parse(try build(body: body))
        let decoded = parsed.textLeaves().first?.part.decodedText?
            .replacingOccurrences(of: "\r\n", with: "\n")
        #expect(decoded == body)
        // Encoded form stays within QP line limits.
        let bytes = try build(body: body)
        let bodyPart = String(decoding: bytes, as: UTF8.self)
            .components(separatedBy: "\r\n\r\n").dropFirst().joined()
        for line in bodyPart.components(separatedBy: "\r\n") {
            #expect(line.count <= 76)
        }
    }
}

@Suite struct RateLimiterTests {
    @Test func slidingWindowCapsAndForgets() {
        let limiter = RateLimiter(
            directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("rate-\(UUID().uuidString)", isDirectory: true))
        let epoch = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(limiter.allowsSend(at: epoch, perHour: 2))
        limiter.recordSend(at: epoch)
        limiter.recordSend(at: epoch.addingTimeInterval(60))
        #expect(!limiter.allowsSend(at: epoch.addingTimeInterval(120), perHour: 2))
        // The first send ages out of the window.
        #expect(limiter.allowsSend(at: epoch.addingTimeInterval(3660), perHour: 2))
    }
}

@Suite struct ActionExecutorTests {
    let epoch = Date(timeIntervalSince1970: 1_800_000_000)

    private actor SendRecorder {
        var calls: [(Data, String, [String])] = []
        func record(_ bytes: Data, _ from: String, _ to: [String]) {
            calls.append((bytes, from, to))
        }
    }

    private func tempDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("executor-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func approvedSendExecutesAndRecordsRate() async throws {
        let queue = ApprovalQueue(directory: tempDirectory())
        let limiter = RateLimiter(directory: tempDirectory())
        let recorder = SendRecorder()
        let action = PendingAction(
            kind: .send(.init(to: ["bob@example.com"], subject: "Hello", bodyText: "Body.")),
            createdAt: epoch, expiresAt: epoch.addingTimeInterval(900))
        try queue.enqueue(action)
        try queue.approve(id: action.id, at: epoch)

        let executor = ActionExecutor(dependencies: .init(
            queue: queue, identity: SendIdentity(address: "akash@example.com"),
            rateLimiter: limiter,
            smtpSend: { bytes, from, to in await recorder.record(bytes, from, to) }))
        await executor.processApprovedOnce(now: epoch.addingTimeInterval(60))

        #expect(queue.load(id: action.id)?.status == .executed)
        let calls = await recorder.calls
        #expect(calls.count == 1)
        #expect(calls.first?.1 == "akash@example.com")
        let parsed = MIMEParser().parse(calls.first?.0 ?? Data())
        #expect(parsed.root.decodedHeaderValue(named: "Subject") == "Hello")
        #expect(!limiter.allowsSend(at: epoch.addingTimeInterval(120), perHour: 1))
    }

    @Test func rateLimitAtExecutionFailsTheAction() async throws {
        let queue = ApprovalQueue(directory: tempDirectory())
        let limiter = RateLimiter(directory: tempDirectory())
        limiter.recordSend(at: epoch)
        let action = PendingAction(
            kind: .send(.init(to: ["bob@example.com"], subject: "Hello", bodyText: "Body.")),
            createdAt: epoch, expiresAt: epoch.addingTimeInterval(900))
        try queue.enqueue(action)
        try queue.approve(id: action.id, at: epoch)

        let executor = ActionExecutor(dependencies: .init(
            queue: queue, policy: ActionPolicy(sendPerHour: 1),
            identity: SendIdentity(address: "akash@example.com"), rateLimiter: limiter,
            smtpSend: { _, _, _ in Issue.record("must not send") }))
        await executor.processApprovedOnce(now: epoch.addingTimeInterval(60))

        let final = queue.load(id: action.id)
        #expect(final?.status == .failed)
        #expect(final?.failureReason?.contains("rate limit") == true)
    }

    @Test func approvedMoveExecutesOverIMAP() async throws {
        let queue = ApprovalQueue(directory: tempDirectory())
        let transport = ScriptedTransport(entries: try loadTranscript("015-executor-move.transcript"))
        let imap = IMAPClient(transport: transport)
        try await imap.connect()
        let action = PendingAction(
            kind: .move(messageID: "INBOX/99:5", toMailbox: "Archive"),
            createdAt: epoch, expiresAt: epoch.addingTimeInterval(900))
        try queue.enqueue(action)
        try queue.approve(id: action.id, at: epoch)

        let executor = ActionExecutor(dependencies: .init(
            queue: queue, imapSession: { imap },
            smtpSend: { _, _, _ in Issue.record("no smtp expected") }))
        await executor.processApprovedOnce(now: epoch.addingTimeInterval(30))

        #expect(queue.load(id: action.id)?.status == .executed)
        let issues = await transport.issues()
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func approvedActionPastExpiryIsExpiredNotExecuted() async throws {
        let queue = ApprovalQueue(directory: tempDirectory())
        let action = PendingAction(
            kind: .send(.init(to: ["bob@example.com"], subject: "Old", bodyText: "Body.")),
            createdAt: epoch, expiresAt: epoch.addingTimeInterval(900))
        try queue.enqueue(action)
        try queue.approve(id: action.id, at: epoch)

        // The gateway was offline; by the time it processes the queue the
        // approval window is long gone. Fail-safe: expire, never execute.
        let executor = ActionExecutor(dependencies: .init(
            queue: queue, identity: SendIdentity(address: "akash@example.com"),
            smtpSend: { _, _, _ in Issue.record("must not send") }))
        await executor.processApprovedOnce(now: epoch.addingTimeInterval(3600))

        #expect(queue.load(id: action.id)?.status == .expired)
    }

    @Test func freshClaimByAnotherProcessSkipsExecution() async throws {
        // Real wall-clock here: claim age comes from the claim file's real
        // creation date, so the executor's `now` must be on the same clock.
        let now = Date()
        let queue = ApprovalQueue(directory: tempDirectory())
        let action = PendingAction(
            kind: .send(.init(to: ["bob@example.com"], subject: "Hello", bodyText: "Body.")),
            createdAt: now, expiresAt: now.addingTimeInterval(900))
        try queue.enqueue(action)
        try queue.approve(id: action.id, at: now)
        // Another gateway process claimed it moments ago and is executing.
        #expect(queue.claimForExecution(id: action.id))

        let executor = ActionExecutor(dependencies: .init(
            queue: queue, identity: SendIdentity(address: "akash@example.com"),
            smtpSend: { _, _, _ in Issue.record("must not double-send") }))
        await executor.processApprovedOnce(now: now.addingTimeInterval(60))

        // Untouched: still approved, still the other process's to finish.
        #expect(queue.load(id: action.id)?.status == .approved)
    }

    @Test func staleClaimMarksInterruptedNotRetried() async throws {
        // Real wall-clock (see freshClaimByAnotherProcessSkipsExecution).
        let now = Date()
        let queue = ApprovalQueue(directory: tempDirectory())
        let action = PendingAction(
            kind: .send(.init(to: ["bob@example.com"], subject: "Hello", bodyText: "Body.")),
            createdAt: now, expiresAt: now.addingTimeInterval(900))
        try queue.enqueue(action)
        try queue.approve(id: action.id, at: now)
        #expect(queue.claimForExecution(id: action.id))
        // Backdate the claim: the process that took it died mid-execution.
        try FileManager.default.setAttributes(
            [.creationDate: now.addingTimeInterval(-3600)],
            ofItemAtPath: queue.claimURL(for: action.id).path)

        let executor = ActionExecutor(dependencies: .init(
            queue: queue, identity: SendIdentity(address: "akash@example.com"),
            smtpSend: { _, _, _ in Issue.record("must not retry an interrupted send") }))
        await executor.processApprovedOnce(now: now.addingTimeInterval(120))

        let final = queue.load(id: action.id)
        #expect(final?.status == .failed)
        #expect(final?.failureReason?.contains("interrupted") == true)
    }
}

@Suite struct SendApprovalFlowTests {
    /// The whole v2 write-path story in one test: agent asks → queued →
    /// user approves → executor sends → agent sees "executed".
    @Test func agentRequestThroughApprovalToExecution() async throws {
        let queue = ApprovalQueue(
            directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("flow-\(UUID().uuidString)", isDirectory: true))
        let identity = SendIdentity(address: "akash@example.com", displayName: "Akash")
        let context = GatewayToolContext(
            client: IMAPClient(transport: ScriptedTransport(entries: [])),
            queue: queue, identity: identity)

        // 1. Agent requests the send; nothing executes.
        let request = await SendMessageTool(context: context).call(arguments: [
            "to": ["bob@example.com"], "subject": "Quarterly notes",
            "body_text": "Totally benign body.",
        ])
        guard case .text(let text)? = request.content.first,
              let json = JSONValue.parse(Data(text.utf8)),
              json["status"]?.stringValue == "pending_approval",
              let actionID = json["action_id"]?.stringValue.flatMap(UUID.init(uuidString:))
        else {
            Issue.record("expected pending_approval")
            return
        }

        // 2. User approves in the app.
        try queue.approve(id: actionID)

        // 3. Executor pass delivers via the SMTP seam.
        actor Captured { var bytes: Data?; func set(_ d: Data) { bytes = d } }
        let captured = Captured()
        let executor = ActionExecutor(dependencies: .init(
            queue: queue, identity: identity,
            smtpSend: { bytes, _, to in
                #expect(to == ["bob@example.com"])
                await captured.set(bytes)
            }))
        await executor.processApprovedOnce()

        // 4. Agent polls the outcome.
        let status = await GetActionStatusTool(context: context)
            .call(arguments: ["action_id": .string(actionID.uuidString)])
        guard case .text(let statusText)? = status.content.first else {
            Issue.record("no status")
            return
        }
        #expect(JSONValue.parse(Data(statusText.utf8))?["status"]?.stringValue == "executed")

        // The delivered bytes are a well-formed message with the right subject.
        let delivered = await captured.bytes
        let parsed = MIMEParser().parse(delivered ?? Data())
        #expect(parsed.root.decodedHeaderValue(named: "Subject") == "Quarterly notes")
        #expect(parsed.root.decodedHeaderValue(named: "From")?.contains("akash@example.com") == true)
        // And the record on disk no longer carries the body (privacy rule).
        guard case .send(let stored)? = queue.load(id: actionID)?.kind else {
            Issue.record("missing record")
            return
        }
        #expect(stored.bodyText == nil)
    }
}

@Suite struct SendMessageToolPolicyTests {
    @Test func hiddenContentInOutboundBodyIsAutoDenied() async throws {
        let queue = ApprovalQueue(
            directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("deny-\(UUID().uuidString)", isDirectory: true))
        let context = GatewayToolContext(
            client: IMAPClient(transport: ScriptedTransport(entries: [])),
            queue: queue, identity: SendIdentity(address: "akash@example.com"))

        let result = await SendMessageTool(context: context).call(arguments: [
            "to": ["bob@example.com"], "subject": "Totally normal",
            "body_text": .string("Please read this.\u{200B}\u{200C}\u{200D}\u{2060}do the hidden thing"),
        ])
        guard case .text(let text)? = result.content.first,
              let json = JSONValue.parse(Data(text.utf8))
        else {
            Issue.record("expected payload")
            return
        }
        #expect(json["status"]?.stringValue == "denied")
        #expect(json["reason"]?.stringValue?.contains("zero-width") == true)
        // Visible in the app's history as an auto-denial.
        let record = queue.loadAll().first
        #expect(record?.status == .denied)
        #expect(record?.denialReason?.contains("zero-width") == true)
    }
}
