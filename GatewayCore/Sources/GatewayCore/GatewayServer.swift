import Foundation

/// Composition root: the tool set over one connected IMAP session, served as
/// MCP. The transport is whatever G1's probe verdict picked (stdio or a
/// localhost socket) — nothing here knows the difference.
public enum GatewayServer {
    public static let name = "mailsentry-gateway"
    public static let version = "2.0.0"

    public static func tools(context: GatewayToolContext) -> [any MCPTool] {
        [
            ListMailboxesTool(context: context),
            ListMessagesTool(context: context),
            SearchMessagesTool(context: context),
            GetMessageTool(context: context),
            SendMessageTool(context: context),
            MoveMessageTool(context: context),
            MarkReadTool(context: context),
            FlagMessageTool(context: context),
            GetActionStatusTool(context: context),
        ]
    }

    public static func run(transport: some StreamTransport, context: GatewayToolContext) async {
        let server = MCPServer(name: name, version: version, tools: tools(context: context))
        await server.serve(transport: transport)
    }
}
