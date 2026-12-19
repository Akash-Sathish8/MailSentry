import Foundation

/// Composition root: the tool set (reads from the extension's store or the
/// mail server, plus approval-gated actions), served as MCP. The transport is whatever G1's probe verdict picked (stdio or a
/// localhost socket) — nothing here knows the difference.
public enum GatewayServer {
    public static let name = "mailsentry-gateway"
    public static let version = "2.0.0"

    public static func tools(context: GatewayToolContext) -> [any MCPTool] {
        // Without an approval queue (no account set up) the action tools are
        // not offered at all, rather than offered and always failing.
        readTools(context: context) + (context.queue == nil ? [] : actionTools(context: context))
    }

    public static let actionsOffMessage =
        "Agent actions are off. The user can turn them on in MailSentry (Approvals → Allow agent actions); each action still needs their approval."

    /// Requesting tools are hidden until the user allows agent actions in the
    /// app (plan §3); `get_action_status` stays, it changes nothing.
    public static func actionTools(context: GatewayToolContext) -> [any MCPTool] {
        let requesting: [any MCPTool] = [
            SendMessageTool(context: context),
            MoveMessageTool(context: context),
            MarkReadTool(context: context),
            FlagMessageTool(context: context),
        ]
        let gated: [any MCPTool] = requesting.map { tool in
            guard let gate = context.actionsAllowed else { return tool }
            return GatedTool(tool, refusal: actionsOffMessage, activity: context.activity, gate: gate)
        }
        return gated + [GetActionStatusTool(context: context)]
    }

    /// Store-backed reads when the extension's store is wired in (v2
    /// default); the server read path otherwise.
    public static func readTools(context: GatewayToolContext) -> [any MCPTool] {
        if let store = context.messages {
            return [
                StoreListMessagesTool(context: context, store: store),
                StoreSearchMessagesTool(context: context, store: store),
                StoreGetMessageTool(context: context, store: store),
            ]
        }
        return [
            ListMailboxesTool(context: context),
            ListMessagesTool(context: context),
            SearchMessagesTool(context: context),
            GetMessageTool(context: context),
        ]
    }

    public static func run(transport: some StreamTransport, context: GatewayToolContext) async {
        let server = MCPServer(name: name, version: version, tools: tools(context: context))
        await server.serve(transport: transport)
    }
}
