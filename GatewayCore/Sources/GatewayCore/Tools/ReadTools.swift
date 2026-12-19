import Foundation
import GatepostCore

/// Shared dependencies for every gateway tool. The store is injectable so
/// tests write to a temp directory instead of the app group.
public struct GatewayToolContext: Sendable {
    /// Server read path (and nothing else). nil when reads come from the Mail
    /// extension's store, which needs no credentials at all.
    public var client: IMAPClient?
    /// Extension-fed read path. When set, the read tools serve this store and
    /// never touch the mail server.
    public var messages: MessageStore?
    /// Finishes semantic checks the Mail extension started but never completed
    /// (it can be suspended right after giving Mail its decision).
    public var classifier: (any InjectionClassifier)?
    /// nil: action tools always shown (tests, legacy). Production passes the
    /// signed-unlock check (plan §3).
    public var actionsAllowed: (@Sendable () -> Bool)?
    public var store: FindingStore?
    public var activity: ActivityLog?
    public var queue: ApprovalQueue?
    public var policy: ActionPolicy
    public var identity: SendIdentity?
    public var rateLimiter: RateLimiter?
    /// Private-alias channel: when set, read tools return only mail
    /// positively attributed to the main address. nil (tests only) disables
    /// the filter — production wiring in the helper always supplies one.
    public var attribution: AddressAttribution?

    public init(
        client: IMAPClient? = nil, messages: MessageStore? = nil,
        classifier: (any InjectionClassifier)? = nil,
        actionsAllowed: (@Sendable () -> Bool)? = nil,
        store: FindingStore? = nil, activity: ActivityLog? = nil,
        queue: ApprovalQueue? = nil, policy: ActionPolicy = ActionPolicy(),
        identity: SendIdentity? = nil, rateLimiter: RateLimiter? = nil,
        attribution: AddressAttribution? = nil
    ) {
        self.client = client
        self.messages = messages
        self.classifier = classifier
        self.actionsAllowed = actionsAllowed
        self.store = store
        self.activity = activity
        self.queue = queue
        self.policy = policy
        self.identity = identity
        self.rateLimiter = rateLimiter
        self.attribution = attribution
    }

    /// Applies the private-alias filter to summary lists. Returning fewer
    /// results than the requested limit is indistinguishable from a smaller
    /// mailbox — private mail's existence is not leaked.
    func visible(_ summaries: [MessageSummary]) -> [MessageSummary] {
        guard let attribution else { return summaries }
        return summaries.filter { attribution.isAttributed($0) }
    }

    /// The server session, for the IMAP read tools only.
    func imap() throws -> IMAPClient {
        guard let client else { throw GatewayUnavailable("no mail server session") }
        return client
    }

    func log(tool: String, argsSummary: String, tier: String? = nil, outcome: String, startedAt: Date) async {
        await activity?.append(
            ActivityEntry(
                tool: tool, argsSummary: argsSummary, verdictTier: tier,
                durationMs: Int(Date().timeIntervalSince(startedAt) * 1000), outcome: outcome))
    }
}

/// Stable message id across sessions: `mailbox/UIDVALIDITY:UID`. Parsed from
/// the right so mailbox names containing `/` or `:` survive.
public enum GatewayMessageID {
    public static func format(mailbox: String, uidValidity: Int?, uid: Int) -> String {
        "\(mailbox)/\(uidValidity ?? 0):\(uid)"
    }

    public static func parse(_ id: String) -> (mailbox: String, uidValidity: Int, uid: Int)? {
        guard let colon = id.lastIndex(of: ":"), let uid = Int(id[id.index(after: colon)...])
        else { return nil }
        let head = id[..<colon]
        guard let slash = head.lastIndex(of: "/"),
              let validity = Int(head[head.index(after: slash)...])
        else { return nil }
        return (String(head[..<slash]), validity, uid)
    }
}

extension ToolResult {
    static func json(_ value: JSONValue) -> ToolResult {
        .text(String(decoding: value.encoded(), as: UTF8.self))
    }
}

private func summaryJSON(_ summary: MessageSummary, mailbox: String, uidValidity: Int?) -> JSONValue {
    // Envelope strings are shown RFC 2047-decoded; agents get readable
    // metadata, never encoded-word puzzles.
    var object: [String: JSONValue] = [
        "id": .string(GatewayMessageID.format(mailbox: mailbox, uidValidity: uidValidity, uid: summary.uid)),
        "flags": .array(summary.flags.map(JSONValue.string)),
    ]
    if let subject = summary.envelope?.subject {
        object["subject"] = .string(RFC2047.decode(subject).text)
    }
    if let from = summary.envelope?.from.first {
        object["from"] = .string(from.email ?? from.name ?? "unknown")
    }
    if let date = summary.envelope?.date { object["date"] = .string(date) }
    if let size = summary.size { object["size"] = .int(size) }
    return .object(object)
}

struct ListMailboxesTool: MCPTool {
    let context: GatewayToolContext
    let name = "list_mailboxes"
    let description = "Lists the mailboxes (folders) in the connected account."
    let inputSchema: JSONValue = ["type": "object", "properties": [:]]

    func call(arguments: JSONValue) async -> ToolResult {
        let started = Date()
        do {
            let mailboxes = try await context.imap().listMailboxes()
            await context.log(tool: name, argsSummary: "", outcome: "ok", startedAt: started)
            return .json(.object([
                "mailboxes": .array(mailboxes.map {
                    .object(["name": .string($0.name), "selectable": .bool($0.isSelectable)])
                })
            ]))
        } catch {
            await context.log(tool: name, argsSummary: "", outcome: "error", startedAt: started)
            return .error("list_mailboxes failed: \(error)")
        }
    }
}

struct ListMessagesTool: MCPTool {
    let context: GatewayToolContext
    let name = "list_messages"
    let description =
        "Lists recent messages in a mailbox (newest last). Returns ids, subjects, senders, dates, flags."
    let inputSchema: JSONValue = [
        "type": "object",
        "properties": [
            "mailbox": ["type": "string", "description": "Mailbox name (default INBOX)."],
            "limit": ["type": "integer", "description": "Max messages to return (default 20, cap 50)."],
        ],
    ]

    func call(arguments: JSONValue) async -> ToolResult {
        let started = Date()
        let mailbox = arguments["mailbox"]?.stringValue ?? "INBOX"
        let limit = min(max(arguments["limit"]?.intValue ?? 20, 1), 50)
        do {
            let selected = try await context.imap().examine(mailbox)
            let uids = try await context.imap().uidSearch("ALL").suffix(limit)
            let summaries = context.visible(
                try await context.imap().fetchSummaries(uids: Array(uids)))
            await context.log(
                tool: name, argsSummary: "mailbox=\(mailbox) limit=\(limit)", outcome: "ok",
                startedAt: started)
            return .json(.object([
                "mailbox": .string(mailbox),
                "messages": .array(summaries.map {
                    summaryJSON($0, mailbox: mailbox, uidValidity: selected.uidValidity)
                }),
            ]))
        } catch {
            await context.log(
                tool: name, argsSummary: "mailbox=\(mailbox)", outcome: "error", startedAt: started)
            return .error("list_messages failed: \(error)")
        }
    }
}

struct SearchMessagesTool: MCPTool {
    let context: GatewayToolContext
    let name = "search_messages"
    let description = "Searches a mailbox's message text and returns matching message summaries."
    let inputSchema: JSONValue = [
        "type": "object",
        "properties": [
            "query": ["type": "string", "description": "Text to search for."],
            "mailbox": ["type": "string", "description": "Mailbox name (default INBOX)."],
        ],
        "required": ["query"],
    ]

    func call(arguments: JSONValue) async -> ToolResult {
        let started = Date()
        guard let query = arguments["query"]?.stringValue, !query.isEmpty else {
            return .error("missing required argument: query")
        }
        let mailbox = arguments["mailbox"]?.stringValue ?? "INBOX"
        // The query is data inside a quoted string, never search syntax.
        let escaped = query
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        do {
            let selected = try await context.imap().examine(mailbox)
            let uids = try await context.imap().uidSearch("TEXT \"\(escaped)\"").suffix(20)
            let summaries = context.visible(
                try await context.imap().fetchSummaries(uids: Array(uids)))
            await context.log(
                tool: name, argsSummary: "mailbox=\(mailbox)", outcome: "ok", startedAt: started)
            return .json(.object([
                "mailbox": .string(mailbox),
                "messages": .array(summaries.map {
                    summaryJSON($0, mailbox: mailbox, uidValidity: selected.uidValidity)
                }),
            ]))
        } catch {
            await context.log(
                tool: name, argsSummary: "mailbox=\(mailbox)", outcome: "error", startedAt: started)
            return .error("search_messages failed: \(error)")
        }
    }
}

struct GetMessageTool: MCPTool {
    let context: GatewayToolContext
    let name = "get_message"
    let description = """
        Fetches one message by id and returns its sanitized visible text. Hidden \
        content is removed and replaced with a [MailSentry removed hidden content] \
        marker; the verdict field reports clean/suspect/flagged.
        """
    let inputSchema: JSONValue = [
        "type": "object",
        "properties": [
            "id": ["type": "string", "description": "Message id from list_messages/search_messages."]
        ],
        "required": ["id"],
    ]

    func call(arguments: JSONValue) async -> ToolResult {
        let started = Date()
        guard let id = arguments["id"]?.stringValue,
              let parsedID = GatewayMessageID.parse(id)
        else {
            return .error("invalid message id; expected mailbox/uidvalidity:uid")
        }
        do {
            let selected = try await context.imap().examine(parsedID.mailbox)
            // A zero validity means the server reported none at listing
            // time; if it reports one now the id cannot be trusted either —
            // hand-crafted `mailbox/0:uid` ids don't skip the check.
            if let current = selected.uidValidity, current != parsedID.uidValidity {
                await context.log(
                    tool: name, argsSummary: "id=\(id)", outcome: "stale_id", startedAt: started)
                return .error(
                    "stale_id: mailbox UIDVALIDITY changed (\(parsedID.uidValidity) -> \(current)); re-run list_messages and use fresh ids")
            }

            let raw = try await context.imap().fetchBody(uid: parsedID.uid)
            let (content, verdict, parsed) = MessageSanitizer().sanitize(raw: raw)

            // Private mail is indistinguishable from absent mail: the error
            // below is constructed through the identical path as the genuine
            // uid-not-found case, and nothing about the message is persisted.
            if let attribution = context.attribution,
               !attribution.isAttributed(headers: parsed.root.headers) {
                await context.log(
                    tool: name, argsSummary: "id=\(id)", outcome: "filtered_private",
                    startedAt: started)
                let notFound = IMAPError(kind: .notFound, message: "uid \(parsedID.uid) not found")
                return .error("get_message failed: \(notFound)")
            }

            // Findings surface in the companion app through the same record
            // pipeline the Mail extension uses.
            if !verdict.findings.isEmpty, let store = context.store {
                try? store.save(
                    FindingRecord.make(raw: raw, parsed: parsed, verdict: verdict, source: .gateway))
            }

            var object: [String: JSONValue] = [
                "id": .string(id),
                "verdict": .string(content.tier.rawValue),
                "not_analyzable": .bool(content.notAnalyzable),
                "removed_content": .array(content.removedContent.map(JSONValue.string)),
                "attachments": .array(content.attachments.map { attachment in
                    var info: [String: JSONValue] = ["size": .int(attachment.sizeBytes)]
                    if let name = attachment.name { info["name"] = .string(name) }
                    if let type = attachment.mediaType { info["media_type"] = .string(type) }
                    return .object(info)
                }),
            ]
            if let subject = content.subject { object["subject"] = .string(subject) }
            if let from = content.from { object["from"] = .string(from) }
            if content.notAnalyzable {
                object["body"] = .string(
                    "[MailSentry withheld this message: it could not be safely analyzed]")
            } else if let body = content.bodyText {
                object["body"] = .string(body)
            }
            await context.log(
                tool: name, argsSummary: "id=\(id)", tier: content.tier.rawValue, outcome: "ok",
                startedAt: started)
            return .json(.object(object))
        } catch {
            await context.log(
                tool: name, argsSummary: "id=\(id)", outcome: "error", startedAt: started)
            return .error("get_message failed: \(error)")
        }
    }
}


struct GatewayUnavailable: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
