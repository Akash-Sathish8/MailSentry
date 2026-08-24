import Foundation

/// JSON-RPC 2.0 constants and response builders. Everything the server emits
/// goes through these so shapes (and therefore fixtures) stay consistent.
public enum JSONRPC {
    public static let version = "2.0"

    public enum ErrorCode {
        public static let parseError = -32700
        public static let invalidRequest = -32600
        public static let methodNotFound = -32601
        public static let invalidParams = -32602
        public static let internalError = -32603
        /// MCP convention for requests arriving before the initialize
        /// handshake completes.
        public static let notInitialized = -32002
    }

    /// `id` is echoed as raw JSONValue rather than a typed id: the server's
    /// job is to answer whatever the client sent, not to police id shapes.
    public static func response(id: JSONValue, result: JSONValue) -> JSONValue {
        .object(["jsonrpc": .string(version), "id": id, "result": result])
    }

    public static func errorResponse(id: JSONValue, code: Int, message: String) -> JSONValue {
        .object([
            "jsonrpc": .string(version),
            "id": id,
            "error": .object(["code": .int(code), "message": .string(message)]),
        ])
    }
}
