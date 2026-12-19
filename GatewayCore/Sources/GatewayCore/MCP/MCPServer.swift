import Foundation

/// MCP server core: a lifecycle state machine over newline-framed JSON-RPC.
/// Transport-agnostic by design — the Option A/B decision (stdio vs localhost
/// HTTP) swaps the `StreamTransport`, not this type. Input is untrusted; every
/// malformed shape gets a structured error or a logged skip, never a crash,
/// same discipline as the MIME parser.
public actor MCPServer {
    enum LifecycleState: Sendable {
        case uninitialized
        case initializing
        case ready
    }

    private let serverName: String
    private let serverVersion: String
    private let toolOrder: [String]
    private let toolsByName: [String: any MCPTool]
    private var state: LifecycleState = .uninitialized

    private let watchInterval: Duration

    public init(
        name: String, version: String, tools: [any MCPTool],
        watchInterval: Duration = .seconds(3)
    ) {
        self.watchInterval = watchInterval
        self.serverName = name
        self.serverVersion = version
        self.toolOrder = tools.map(\.name)
        self.toolsByName = Dictionary(uniqueKeysWithValues: tools.map { ($0.name, $0) })
    }

    /// Reads chunks, frames lines, answers requests until end-of-stream.
    /// Send failures are non-fatal: a vanished client surfaces as EOF on the
    /// next receive, which is the clean exit path.
    public func serve(transport: some StreamTransport) async {
        let sender = SerialSender(transport: transport)
        // Tools that come and go (agent actions, plan §3): tell the client
        // when the listed set changes. Many clients ignore this, which is why
        // a hidden tool also refuses calls.
        let interval = watchInterval
        let watcher: Task<Void, Never>? = hasDynamicTools ? Task { [weak self] in
            var last = await self?.visibleNames() ?? []
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, await self.isReady else { continue }
                let now = await self.visibleNames()
                if now != last {
                    last = now
                    await sender.send(LineFramer.frame(Self.listChangedNotification))
                }
            }
        } : nil
        defer { watcher?.cancel() }

        var framer = LineFramer()
        while true {
            let chunk: Data?
            do { chunk = try await transport.receive() } catch { break }
            guard let chunk else { break }

            let lines: [Data]
            do {
                lines = try framer.append(chunk)
            } catch {
                let response = JSONRPC.errorResponse(
                    id: .null, code: JSONRPC.ErrorCode.invalidRequest,
                    message: "line exceeds \(LineFramer.maxLineLength) bytes")
                await sender.send(LineFramer.frame(response.encoded()))
                continue
            }
            for line in lines where !line.isEmpty {
                if let response = await handle(line: line) {
                    await sender.send(LineFramer.frame(response))
                }
            }
        }
        await transport.close()
    }

    static let listChangedNotification = Data(
        #"{"jsonrpc":"2.0","method":"notifications/tools/list_changed"}"#.utf8)

    private var hasDynamicTools: Bool {
        toolsByName.values.contains { $0 is GatedTool }
    }

    var isReady: Bool { state == .ready }

    func visibleNames() -> [String] {
        toolOrder.filter { toolsByName[$0]?.isAvailable == true }
    }

    /// Processes one JSON-RPC line and returns the encoded response, or nil
    /// when none is owed (notifications, unanswerable garbage).
    public func handle(line: Data) async -> Data? {
        guard let message = JSONValue.parse(line) else {
            return JSONRPC.errorResponse(
                id: .null, code: JSONRPC.ErrorCode.parseError, message: "parse error"
            ).encoded()
        }
        guard case .object(let object) = message else {
            let message = message.arrayValue != nil
                ? "batch requests are not supported" : "request must be an object"
            return JSONRPC.errorResponse(
                id: .null, code: JSONRPC.ErrorCode.invalidRequest, message: message
            ).encoded()
        }

        let id = object["id"]
        guard let method = object["method"]?.stringValue else {
            guard let id else { return nil }
            return JSONRPC.errorResponse(
                id: id, code: JSONRPC.ErrorCode.invalidRequest, message: "missing method"
            ).encoded()
        }
        let params = object["params"] ?? .object([:])

        // Notifications: only the lifecycle one has an effect; the rest are
        // ignored without a response, per JSON-RPC.
        guard let id else {
            if method == "notifications/initialized", state == .initializing {
                state = .ready
            }
            return nil
        }

        return respond(to: method, id: id, params: params, result: await dispatch(method: method, params: params))
    }

    private enum Outcome {
        case result(JSONValue)
        case error(code: Int, message: String)
    }

    private func respond(to method: String, id: JSONValue, params: JSONValue, result: Outcome) -> Data {
        switch result {
        case .result(let value):
            return JSONRPC.response(id: id, result: value).encoded()
        case .error(let code, let message):
            return JSONRPC.errorResponse(id: id, code: code, message: message).encoded()
        }
    }

    private func dispatch(method: String, params: JSONValue) async -> Outcome {
        switch method {
        case "initialize":
            guard state == .uninitialized else {
                return .error(
                    code: JSONRPC.ErrorCode.invalidRequest,
                    message: "initialize may only be sent once")
            }
            state = .initializing
            // Echo the requested protocol version: this server's surface is
            // small enough to be identical across the versions in the wild.
            let requested = params["protocolVersion"]?.stringValue ?? "2025-06-18"
            return .result(.object([
                "protocolVersion": .string(requested),
                "capabilities": .object([
                    "tools": .object(hasDynamicTools ? ["listChanged": .bool(true)] : [:])
                ]),
                "serverInfo": .object([
                    "name": .string(serverName),
                    "version": .string(serverVersion),
                ]),
            ]))

        case "ping":
            return .result(.object([:]))

        case "tools/list":
            guard state == .ready else { return notInitialized }
            return .result(.object([
                "tools": .array(visibleNames().compactMap { toolsByName[$0]?.descriptor })
            ]))

        case "tools/call":
            guard state == .ready else { return notInitialized }
            guard let toolName = params["name"]?.stringValue else {
                return .error(
                    code: JSONRPC.ErrorCode.invalidParams, message: "missing tool name")
            }
            guard let tool = toolsByName[toolName] else {
                return .error(
                    code: JSONRPC.ErrorCode.invalidParams, message: "unknown tool: \(toolName)")
            }
            let result = await tool.call(arguments: params["arguments"] ?? .object([:]))
            return .result(result.jsonValue)

        default:
            return .error(
                code: JSONRPC.ErrorCode.methodNotFound, message: "method not found: \(method)")
        }
    }

    private var notInitialized: Outcome {
        .error(code: JSONRPC.ErrorCode.notInitialized, message: "server not initialized")
    }
}

/// One write at a time: responses and change notifications come from
/// different tasks, and a frame must never interleave with another.
actor SerialSender {
    private let transport: any StreamTransport
    private var tail: Task<Void, Never>?

    init(transport: any StreamTransport) { self.transport = transport }

    func send(_ data: Data) async {
        let previous = tail
        let transport = self.transport
        let task = Task {
            await previous?.value
            try? await transport.send(data)
        }
        tail = task
        await task.value
    }
}

/// A tool shown and callable only while `gate` says so. A call while it is
/// hidden is refused with a message the agent can relay, and logged.
public struct GatedTool: MCPTool {
    public let base: any MCPTool
    public let gate: @Sendable () -> Bool
    public let refusal: String
    public let activity: ActivityLog?

    public init(
        _ base: any MCPTool, refusal: String, activity: ActivityLog?,
        gate: @escaping @Sendable () -> Bool
    ) {
        self.base = base
        self.gate = gate
        self.refusal = refusal
        self.activity = activity
    }

    public var name: String { base.name }
    public var description: String { base.description }
    public var inputSchema: JSONValue { base.inputSchema }
    public var isAvailable: Bool { gate() }

    public func call(arguments: JSONValue) async -> ToolResult {
        guard gate() else {
            await activity?.append(ActivityEntry(
                tool: name, argsSummary: "", durationMs: 0, outcome: "refused: agent actions off"))
            return .error(refusal)
        }
        return await base.call(arguments: arguments)
    }
}
