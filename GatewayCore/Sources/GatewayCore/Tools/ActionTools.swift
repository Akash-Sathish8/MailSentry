import Foundation
import GatepostCore

/// Mutating tools. Every one enqueues a pending action and returns
/// immediately with `pending_approval` — nothing executes until the user
/// approves it in the companion app (execution wiring lands with the SMTP
/// path). Agents poll `get_action_status`.
private func enqueue(
    _ kind: PendingAction.Kind, context: GatewayToolContext, tool: String, argsSummary: String
) async -> ToolResult {
    let started = Date()
    guard let queue = context.queue else {
        return .error("\(tool) unavailable: approval queue is not configured")
    }
    let action = PendingAction(
        kind: kind, createdAt: started, expiresAt: context.policy.expiryDate(from: started))
    do {
        try queue.enqueue(action)
    } catch {
        await context.log(tool: tool, argsSummary: argsSummary, outcome: "error", startedAt: started)
        return .error("\(tool) failed to enqueue: \(error)")
    }
    await context.log(tool: tool, argsSummary: argsSummary, outcome: "pending_approval", startedAt: started)
    return .json(.object([
        "status": .string("pending_approval"),
        "action_id": .string(action.id.uuidString),
        "expires_at": .string(ISO8601DateFormatter().string(from: action.expiresAt)),
        "note": .string(
            "This action requires the user's approval. Open MailSentry to approve or deny it; poll get_action_status for the outcome."),
    ]))
}

struct SendMessageTool: MCPTool {
    let context: GatewayToolContext
    let name = "send_message"
    let description = """
        Sends a plain-text email as the account owner once the user approves it. \
        Calling this tool is how you ask: MailSentry shows the user the exact message \
        and nothing is sent until they approve it there, so there is no need to ask \
        for confirmation in chat first. Returns pending_approval and an action_id.
        """
    let inputSchema: JSONValue = [
        "type": "object",
        "properties": [
            "to": [
                "type": "array", "items": ["type": "string"],
                "description": "Recipient email addresses.",
            ],
            "subject": ["type": "string"],
            "body_text": ["type": "string", "description": "Plain-text body."],
            "in_reply_to": [
                "type": "string",
                "description": "Optional message id (from list_messages) this replies to.",
            ],
        ],
        "required": ["to", "subject", "body_text"],
    ]

    func call(arguments: JSONValue) async -> ToolResult {
        guard let to = arguments["to"]?.arrayValue?.compactMap(\.stringValue), !to.isEmpty else {
            return .error("missing required argument: to")
        }
        guard let subject = arguments["subject"]?.stringValue else {
            return .error("missing required argument: subject")
        }
        guard let body = arguments["body_text"]?.stringValue else {
            return .error("missing required argument: body_text")
        }
        guard let identity = context.identity else {
            return .error("send_message unavailable: no sending identity is configured")
        }

        // Build the actual outgoing artifact now and scan it — an injected
        // agent must not be able to relay hidden payloads under the user's
        // identity. Invalid addresses fail here too, before anything queues.
        let builtBytes: Data
        do {
            builtBytes = try RFC5322Builder.build(
                OutgoingMessage(
                    fromDisplayName: identity.displayName, fromAddress: identity.address,
                    to: to, subject: subject, bodyText: body,
                    inReplyTo: arguments["in_reply_to"]?.stringValue, date: Date()))
        } catch {
            return .error("send_message rejected: \(error)")
        }

        let payload = PendingAction.SendPayload(
            to: to, subject: subject, bodyText: body,
            inReplyTo: arguments["in_reply_to"]?.stringValue)
        let argsSummary = "to=\(to.joined(separator: ",")) subject=\(subject.prefix(60))"

        let outboundFindings = MessageScanner().scan(builtBytes).findings
        if !outboundFindings.isEmpty {
            let detectors = Set(outboundFindings.map(\.detectorID)).sorted().joined(separator: ", ")
            return await enqueueDenied(
                .send(payload), reason: "outbound scan found hidden content (\(detectors))",
                context: context, tool: name, argsSummary: argsSummary)
        }
        if let limiter = context.rateLimiter,
           !limiter.allowsSend(perHour: context.policy.sendPerHour) {
            return await enqueueDenied(
                .send(payload), reason: "send rate limit reached (\(context.policy.sendPerHour)/hour)",
                context: context, tool: name, argsSummary: argsSummary)
        }
        return await enqueue(.send(payload), context: context, tool: name, argsSummary: argsSummary)
    }
}

/// Records the request as auto-denied — visible in the app's history — and
/// tells the agent plainly why.
private func enqueueDenied(
    _ kind: PendingAction.Kind, reason: String, context: GatewayToolContext, tool: String,
    argsSummary: String
) async -> ToolResult {
    let started = Date()
    guard let queue = context.queue else {
        return .error("\(tool) unavailable: approval queue is not configured")
    }
    let action = PendingAction(
        kind: kind, createdAt: started, expiresAt: context.policy.expiryDate(from: started))
    var fields: [String: JSONValue] = [
        "status": .string("denied"),
        "action_id": .string(action.id.uuidString),
        "reason": .string(reason),
    ]
    do {
        try queue.enqueue(action)
        try queue.markDenied(id: action.id, reason: reason, at: started)
        await context.log(
            tool: tool, argsSummary: argsSummary, outcome: "denied", startedAt: started)
    } catch {
        // The denial itself is true regardless; a tool error here would
        // invite the agent to retry a send we just refused. But a silently
        // missing record left action_id dangling and the app's history blind.
        fields["note"] = .string(
            "the denial record could not be stored; action_id will not resolve")
        await context.log(
            tool: tool, argsSummary: argsSummary, outcome: "error", startedAt: started)
    }
    return .json(.object(fields))
}

/// Server ids (`mailbox/validity:uid`) and store ids (`m-…`) are both
/// accepted; the executor resolves a store id on the server at execution time.
func isActionableMessageID(_ id: String) -> Bool {
    GatewayMessageID.parse(id) != nil || MessageStore.isValidID(id)
}

struct MoveMessageTool: MCPTool {
    let context: GatewayToolContext
    let name = "move_message"
    let description = "Moves a message to another mailbox once the user approves it. Calling this tool is how you ask: MailSentry shows the user the request and nothing changes until they approve it there, so there is no need to ask for confirmation in chat first."
    let inputSchema: JSONValue = [
        "type": "object",
        "properties": [
            "id": ["type": "string", "description": "Message id from list_messages."],
            "mailbox": ["type": "string", "description": "Destination mailbox name."],
        ],
        "required": ["id", "mailbox"],
    ]

    func call(arguments: JSONValue) async -> ToolResult {
        guard let id = arguments["id"]?.stringValue, isActionableMessageID(id) else {
            return .error("invalid message id")
        }
        guard let mailbox = arguments["mailbox"]?.stringValue, !mailbox.isEmpty else {
            return .error("missing required argument: mailbox")
        }
        return await enqueue(
            .move(messageID: id, toMailbox: mailbox), context: context, tool: name,
            argsSummary: "id=\(id) mailbox=\(mailbox)")
    }
}

struct MarkReadTool: MCPTool {
    let context: GatewayToolContext
    let name = "mark_read"
    let description = "Marks a message as read once the user approves it. Calling this tool is how you ask: MailSentry shows the user the request and nothing changes until they approve it there, so there is no need to ask for confirmation in chat first."
    let inputSchema: JSONValue = [
        "type": "object",
        "properties": ["id": ["type": "string"]],
        "required": ["id"],
    ]

    func call(arguments: JSONValue) async -> ToolResult {
        guard let id = arguments["id"]?.stringValue, isActionableMessageID(id) else {
            return .error("invalid message id")
        }
        return await enqueue(.markRead(messageID: id), context: context, tool: name, argsSummary: "id=\(id)")
    }
}

struct FlagMessageTool: MCPTool {
    let context: GatewayToolContext
    let name = "flag_message"
    let description = "Flags a message once the user approves it. Calling this tool is how you ask: MailSentry shows the user the request and nothing changes until they approve it there, so there is no need to ask for confirmation in chat first."
    let inputSchema: JSONValue = [
        "type": "object",
        "properties": ["id": ["type": "string"]],
        "required": ["id"],
    ]

    func call(arguments: JSONValue) async -> ToolResult {
        guard let id = arguments["id"]?.stringValue, isActionableMessageID(id) else {
            return .error("invalid message id")
        }
        return await enqueue(.flag(messageID: id), context: context, tool: name, argsSummary: "id=\(id)")
    }
}

struct GetActionStatusTool: MCPTool {
    let context: GatewayToolContext
    let name = "get_action_status"
    let description = "Reports the status of a previously requested action."
    let inputSchema: JSONValue = [
        "type": "object",
        "properties": ["action_id": ["type": "string"]],
        "required": ["action_id"],
    ]

    func call(arguments: JSONValue) async -> ToolResult {
        guard let raw = arguments["action_id"]?.stringValue, let id = UUID(uuidString: raw) else {
            return .error("invalid action_id")
        }
        guard let queue = context.queue else {
            return .error("approval queue is not configured")
        }
        // Lazy expiry: an overdue action reads as expired even if no sweep ran.
        _ = queue.expireStale()
        guard let action = queue.load(id: id) else {
            return .error("no such action")
        }
        var object: [String: JSONValue] = [
            "action_id": .string(action.id.uuidString),
            "kind": .string(action.kind.name),
            "status": .string(action.status.rawValue),
        ]
        if let reason = action.denialReason { object["denial_reason"] = .string(reason) }
        if let reason = action.failureReason { object["failure_reason"] = .string(reason) }
        return .json(.object(object))
    }
}
