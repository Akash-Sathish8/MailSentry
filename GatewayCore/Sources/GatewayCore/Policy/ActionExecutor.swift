import Foundation
import GatepostCore

public struct SendIdentity: Sendable, Equatable {
    public var address: String
    public var displayName: String?

    public init(address: String, displayName: String? = nil) {
        self.address = address
        self.displayName = displayName
    }
}

/// Executes approved actions and records their outcomes. Sends go through the
/// injected session closure (production: an SMTPClient over TLS; tests: a
/// capturing stub) — the executor owns policy, not sockets.
///
/// IMAP mutations get a fresh session per action rather than sharing the
/// gateway's tool-call client: actors are reentrant across suspension points,
/// so a shared client would let a tool's EXAMINE land between this executor's
/// SELECT and its UID command and redirect the mutation at the wrong mailbox.
public actor ActionExecutor {
    /// A claim older than this with the action still `.approved` means the
    /// executing process died mid-action; longer than any command timeout.
    public static let interruptedClaimSeconds: TimeInterval = 600

    /// How approvals are checked before execution (D16).
    public enum ApprovalCheck: Sendable {
        /// Tests and fixtures only.
        case unchecked
        /// Production: a valid HMAC from the app's key, looked up per check so
        /// a key the app creates later is picked up. No key refuses every
        /// approval.
        case signed(key: @Sendable () -> ActionSigner?)
    }

    public struct Dependencies: Sendable {
        public var queue: ApprovalQueue
        public var approvalCheck: ApprovalCheck
        public var policy: ActionPolicy
        public var identity: SendIdentity?
        /// Fresh connected+authenticated session per action; closed after.
        public var imapSession: (@Sendable () async throws -> IMAPClient)?
        public var rateLimiter: RateLimiter?
        public var activity: ActivityLog?
        /// The extension's store, for resolving `m-…` ids to a server message.
        public var messages: MessageStore?
        /// (messageBytes, from, recipients) — throws on delivery failure.
        public var smtpSend: @Sendable (Data, String, [String]) async throws -> Void

        public init(
            queue: ApprovalQueue, policy: ActionPolicy = ActionPolicy(),
            identity: SendIdentity? = nil,
            imapSession: (@Sendable () async throws -> IMAPClient)? = nil,
            rateLimiter: RateLimiter? = nil, activity: ActivityLog? = nil,
            messages: MessageStore? = nil,
            approvalCheck: ApprovalCheck = .unchecked,
            smtpSend: @escaping @Sendable (Data, String, [String]) async throws -> Void
        ) {
            self.queue = queue
            self.approvalCheck = approvalCheck
            self.policy = policy
            self.identity = identity
            self.imapSession = imapSession
            self.rateLimiter = rateLimiter
            self.activity = activity
            self.messages = messages
            self.smtpSend = smtpSend
        }
    }

    private let dependencies: Dependencies

    public init(dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    /// Poll loop for the running gateway: expiry sweep + execute approved.
    public func run(pollSeconds: Double = 2) async {
        while !Task.isCancelled {
            await processApprovedOnce()
            try? await Task.sleep(nanoseconds: UInt64(pollSeconds * 1_000_000_000))
        }
    }

    /// Single pass, separated for tests.
    public func processApprovedOnce(now: Date = Date()) async {
        _ = dependencies.queue.expireStale(now: now)
        for action in dependencies.queue.loadAll() where action.status == .approved {
            // Approval must still be inside its window at execution time —
            // the app refuses stale clicks, but an offline gateway coming
            // back hours later must not act on old context either.
            if action.expiresAt < now {
                try? dependencies.queue.expireApproved(id: action.id, at: now)
                continue
            }
            if case .signed(let key) = dependencies.approvalCheck,
               key()?.verify(action.approvalSignature, for: action.approvalMessage) != true {
                // Written into the app group by something other than the
                // MailSentry app, or edited after approval.
                try? dependencies.queue.markFailed(
                    id: action.id,
                    reason: "not approved in MailSentry (approval signature missing or invalid)",
                    at: now)
                await dependencies.activity?.append(ActivityEntry(
                    tool: "executor", argsSummary: "action=\(action.kind.name)",
                    durationMs: 0, outcome: "refused: unsigned approval"))
                continue
            }
            if dependencies.queue.claimForExecution(id: action.id) {
                await execute(action, now: now)
            } else if let age = dependencies.queue.claimAge(id: action.id, now: now),
                      age > Self.interruptedClaimSeconds {
                // Claimed long ago and still approved: the claiming process
                // died mid-execution. Whether the action went out is unknown,
                // so never retry — a duplicate send is the worse failure.
                try? dependencies.queue.markFailed(
                    id: action.id,
                    reason: "interrupted during execution; not retried automatically",
                    at: now)
            }
            // Fresh claim held by another process: it is executing right now.
        }
    }

    private func execute(_ action: PendingAction, now: Date) async {
        let started = Date()
        do {
            switch action.kind {
            case .send(let payload):
                try await executeSend(payload, now: now)
            case .move(let messageID, let toMailbox):
                let imap = try await openIMAP()
                let (mailbox, uid) = try await located(messageID, on: imap)
                _ = try await imap.select(mailbox)
                try await imap.move(uid: uid, to: toMailbox)
                await imap.logout()
            case .markRead(let messageID):
                let imap = try await openIMAP()
                let (mailbox, uid) = try await located(messageID, on: imap)
                _ = try await imap.select(mailbox)
                try await imap.addFlags(uid: uid, flags: ["\\Seen"])
                await imap.logout()
            case .flag(let messageID):
                let imap = try await openIMAP()
                let (mailbox, uid) = try await located(messageID, on: imap)
                _ = try await imap.select(mailbox)
                try await imap.addFlags(uid: uid, flags: ["\\Flagged"])
                await imap.logout()
            }
            try? dependencies.queue.markExecuted(id: action.id, at: now)
            await dependencies.activity?.append(
                ActivityEntry(
                    tool: "execute:\(action.kind.name)", argsSummary: "action=\(action.id)",
                    durationMs: Int(Date().timeIntervalSince(started) * 1000), outcome: "executed"))
        } catch {
            try? dependencies.queue.markFailed(id: action.id, reason: "\(error)", at: now)
            await dependencies.activity?.append(
                ActivityEntry(
                    tool: "execute:\(action.kind.name)", argsSummary: "action=\(action.id)",
                    durationMs: Int(Date().timeIntervalSince(started) * 1000), outcome: "failed"))
        }
    }

    private func executeSend(_ payload: PendingAction.SendPayload, now: Date) async throws {
        guard let identity = dependencies.identity else {
            throw ExecutorError("sending is not configured (no account identity)")
        }
        guard let body = payload.bodyText else {
            throw ExecutorError("outgoing body missing from action record")
        }
        // Approval can outlive the window that was checked at enqueue.
        if let limiter = dependencies.rateLimiter,
           !limiter.allowsSend(at: now, perHour: dependencies.policy.sendPerHour) {
            throw ExecutorError("send rate limit reached (\(dependencies.policy.sendPerHour)/hour)")
        }
        // Same trimmed form in RCPT TO as in the built headers.
        let recipients = payload.to.map { $0.trimmingCharacters(in: .whitespaces) }
        let message = OutgoingMessage(
            fromDisplayName: identity.displayName, fromAddress: identity.address,
            to: recipients, subject: payload.subject, bodyText: body,
            inReplyTo: payload.inReplyTo, date: now)
        let bytes = try RFC5322Builder.build(message)
        try await dependencies.smtpSend(bytes, identity.address, recipients)
        dependencies.rateLimiter?.recordSend(at: now)
    }

    private func located(_ messageID: String, on imap: IMAPClient) async throws
        -> (mailbox: String, uid: Int)
    {
        if let parsed = GatewayMessageID.parse(messageID) {
            return (parsed.mailbox, parsed.uid)
        }
        guard MessageStore.isValidID(messageID) else {
            throw ExecutorError("invalid message id: \(messageID)")
        }
        return try await resolveStoreID(messageID, on: imap)
    }

    /// A store id names what the agent read, not where it lives on the
    /// server. Resolve it by Message-ID in INBOX and act only if exactly one
    /// message matches AND that message scrubs to the same content hash the
    /// agent saw. Message-ID is sender-controlled, so a duplicate or a
    /// look-alike must never redirect an approved action. Fail closed.
    private func resolveStoreID(_ id: String, on imap: IMAPClient) async throws
        -> (mailbox: String, uid: Int)
    {
        guard let stored = dependencies.messages?.load(id: id) else {
            throw ExecutorError("message \(id) is no longer stored")
        }
        guard let header = stored.messageIDHeader, !header.isEmpty else {
            throw ExecutorError("message \(id) has no Message-ID to find it on the server")
        }
        let mailbox = "INBOX"
        _ = try await imap.examine(mailbox)
        let escaped = header
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let uids = try await imap.uidSearch("HEADER Message-ID \"\(escaped)\"")
        guard uids.count == 1, let uid = uids.first else {
            throw ExecutorError(
                uids.isEmpty
                    ? "message \(id) was not found in \(mailbox)"
                    : "message \(id) matches \(uids.count) server messages; refusing to guess")
        }
        let raw = try await imap.fetchBody(uid: uid)
        let (content, _, _) = MessageSanitizer().sanitize(raw: raw)
        let hash = ScrubbedMessage.contentHash(subject: content.subject, body: content.bodyText ?? "")
        guard hash == stored.contentHash else {
            throw ExecutorError("message \(id) on the server differs from the copy the agent read")
        }
        return (mailbox, uid)
    }

    private func openIMAP() async throws -> IMAPClient {
        guard let factory = dependencies.imapSession else {
            throw ExecutorError("IMAP session unavailable")
        }
        return try await factory()
    }
}

struct ExecutorError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
