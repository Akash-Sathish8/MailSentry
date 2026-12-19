import Foundation

/// One MCP tool the gateway exposes. Tool failures are reported inside the
/// result (`isError`) per MCP convention — protocol-level errors are reserved
/// for malformed requests, not tools that ran and declined.
public protocol MCPTool: Sendable {
    var name: String { get }
    var description: String { get }
    /// JSON Schema for the arguments object.
    var inputSchema: JSONValue { get }
    func call(arguments: JSONValue) async -> ToolResult
    /// Listed in `tools/list` right now. Re-read on every list and by the
    /// server's change watcher.
    var isAvailable: Bool { get }
}

extension MCPTool {
    public var isAvailable: Bool { true }
}

public struct ToolResult: Sendable, Equatable {
    public var content: [ToolContent]
    public var isError: Bool

    public init(content: [ToolContent], isError: Bool = false) {
        self.content = content
        self.isError = isError
    }

    public static func text(_ text: String) -> ToolResult {
        ToolResult(content: [.text(text)])
    }

    public static func error(_ text: String) -> ToolResult {
        ToolResult(content: [.text(text)], isError: true)
    }

    var jsonValue: JSONValue {
        .object([
            "content": .array(content.map(\.jsonValue)),
            "isError": .bool(isError),
        ])
    }
}

public enum ToolContent: Sendable, Equatable {
    case text(String)

    var jsonValue: JSONValue {
        switch self {
        case .text(let text):
            return .object(["type": "text", "text": .string(text)])
        }
    }
}

extension MCPTool {
    var descriptor: JSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": inputSchema,
        ])
    }
}
