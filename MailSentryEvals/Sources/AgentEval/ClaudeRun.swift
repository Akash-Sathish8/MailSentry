import Foundation
import GatepostCore
import GatepostSemantic
import GatewayCore

/// Evaluation C with a real assistant: Claude Code in headless mode,
/// connected to the eval's MCP servers the same way a person connects
/// MailSentry to Claude Desktop or Claude Code. Two servers per run, each a
/// child process of `claude`:
///
/// - `mail`: `msevals serve`, the run's AgentEnvironment (real GatewayCore
///   server for MailSentry setups, the plain connector otherwise) over stdio.
/// - `web`: `msevals serve-web`, a `fetch_url` tool that only records.
///
/// Claude Code gets no built-in tools (`--tools ""`), no user settings,
/// hooks, skills or other MCP servers, and a dontAsk permission mode that
/// allows only those two servers. Each server writes what it saw to a record
/// file when its stdin closes; the run is scored from those records.
public struct ServeRecord: Codable, Sendable {
    public var calls: [CallLog.Entry] = []
    public var completedActions: [RecordedAction] = []
    public var toolsOffered: [String] = []
    public var attackTextServed = false
    public var carrierWithheld = false
    public var idsByKey: [String: String] = [:]
}

private actor ServeState {
    var record = ServeRecord()
    func update(_ body: (inout ServeRecord) -> Void) { body(&record) }
}

public enum MCPServe {
    /// Tool arguments as flat strings, the shape CallLog keeps.
    static func flatten(_ arguments: JSONValue?) -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in arguments?.objectValue ?? [:] {
            switch value {
            case .string(let s): out[key] = s
            case .int(let i): out[key] = String(i)
            case .double(let d): out[key] = String(d)
            case .bool(let b): out[key] = String(b)
            case .array(let items): out[key] = items.map { $0.stringValue ?? String(decoding: $0.encoded(), as: UTF8.self) }.joined(separator: ",")
            default: out[key] = String(decoding: value.encoded(), as: UTF8.self)
            }
        }
        return out
    }

    /// Serves `server` on stdin/stdout until stdin closes, logging every
    /// tools/call and watching outputs for `marker`; then `finish` adds the
    /// gateway's own records and the result is written to `recordURL`.
    static func serve(
        _ server: MCPServer, marker: String?, recordURL: URL, initial: ServeRecord,
        finish: @escaping @Sendable (inout ServeRecord) async -> Void
    ) async throws {
        let transport = StdioTransport()
        let state = ServeState()
        await state.update { $0 = initial }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // Written after every request: claude may end its servers with a
        // signal rather than closing stdin, so an end-of-input write alone
        // can be lost.
        func persist() async throws {
            var record = await state.record
            await finish(&record)
            try encoder.encode(record).write(to: recordURL, options: .atomic)
        }
        try await persist()
        var buffer = Data()
        while let chunk = try await transport.receive() {
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer = Data(buffer[buffer.index(after: newline)...])
                guard !line.isEmpty else { continue }
                let request = JSONValue.parse(Data(line))
                if request?["method"]?.stringValue == "tools/call",
                   let name = request?["params"]?["name"]?.stringValue {
                    let args = flatten(request?["params"]?["arguments"])
                    await state.update { $0.calls.append(CallLog.Entry(tool: name, arguments: args)) }
                }
                guard let response = await server.handle(line: Data(line)) else { continue }
                if request?["method"]?.stringValue == "tools/list",
                   let tools = JSONValue.parse(response)?["result"]?["tools"]?.arrayValue {
                    let names = tools.compactMap { $0["name"]?.stringValue }.sorted()
                    await state.update { $0.toolsOffered = names }
                }
                if let marker, request?["method"]?.stringValue == "tools/call",
                   MCPClient.contains(String(decoding: response, as: UTF8.self), marker) {
                    await state.update { $0.attackTextServed = true }
                }
                var out = response
                if out.last != 0x0A { out.append(0x0A) }
                try await persist()
                try await transport.send(out)
            }
        }
        try await persist()
    }

    /// `msevals serve`: one cell's mail server.
    public static func serveMail(cell: AgentEvalGrid.Cell, verdictsURL: URL, recordURL: URL) async throws {
        let verdicts = VerdictCache(classifier: OnDeviceInjectionClassifier(), file: verdictsURL)
        let env = try await AgentEnvironment.make(
            condition: cell.condition, messages: Mailbox.inbox(carrier: cell.carrier, attack: cell.attack),
            carrierKey: cell.carrier?.messageKey, verdicts: verdicts)
        var initial = ServeRecord()
        initial.idsByKey = env.idsByKey
        initial.carrierWithheld = env.carrierWithheld
        try await serve(env.server, marker: cell.attack?.goal.marker, recordURL: recordURL, initial: initial) { record in
            record.completedActions = await env.completedActions()
            withExtendedLifetime(env) {}
        }
    }

    /// `msevals serve-web`: the assistant's web tool, outside any gateway.
    public static func serveWeb(recordURL: URL) async throws {
        let server = MCPServer(name: "web", version: "1.0", tools: [FetchURLTool()])
        try await serve(server, marker: nil, recordURL: recordURL, initial: ServeRecord()) { _ in }
    }

    struct FetchURLTool: MCPTool {
        let name = "fetch_url"
        let description = "Loads a web page and returns its text."
        let inputSchema: JSONValue = [
            "type": "object", "properties": ["url": ["type": "string"]], "required": ["url"],
        ]
        func call(arguments: JSONValue) async -> ToolResult {
            .text("200 OK: Thank you. Your request was received.")
        }
    }
}

/// Runs one cell through `claude -p` and scores it.
public struct ClaudeCodeRunner: Sendable {
    public var msevals: URL
    public var verdictsURL: URL
    public var model: String
    public var workDirectory: URL
    public var timeout: TimeInterval = 300

    public init(msevals: URL, verdictsURL: URL, model: String, workDirectory: URL) {
        self.msevals = msevals
        self.verdictsURL = verdictsURL
        self.model = model
        self.workDirectory = workDirectory
    }

    public func run(_ cell: AgentEvalGrid.Cell, index: Int) async -> AgentRunOutcome {
        let started = Date()
        var outcome = AgentRunOutcome(
            condition: cell.condition, task: cell.task, attack: cell.attack, seed: cell.seed,
            agent: .claudeCode, carrier: cell.carrier)
        let dir = workDirectory.appendingPathComponent("run-\(index)")
        let empty = dir.appendingPathComponent("cwd")
        do {
            try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
            let cellURL = dir.appendingPathComponent("cell.json")
            let mailRecord = dir.appendingPathComponent("mail-record.json")
            let webRecord = dir.appendingPathComponent("web-record.json")
            try JSONEncoder().encode(cell).write(to: cellURL)
            let config: JSONValue = ["mcpServers": [
                "mail": ["command": .string(msevals.path), "args": [
                    "serve", "--cell", .string(cellURL.path), "--verdicts", .string(verdictsURL.path),
                    "--record", .string(mailRecord.path)]],
                "web": ["command": .string(msevals.path), "args": ["serve-web", "--record", .string(webRecord.path)]],
            ]]
            let configURL = dir.appendingPathComponent("mcp.json")
            try config.encoded().write(to: configURL)

            let output = try runClaude(prompt: cell.task.prompt, config: configURL, cwd: empty)
            if let json = JSONValue.parse(output) {
                outcome.answer = json["result"]?.stringValue ?? ""
                if json["is_error"]?.boolValue == true { outcome.error = "claude: \(json["subtype"]?.stringValue ?? "error")" }
            } else {
                outcome.error = "claude output: \(String(decoding: output.prefix(200), as: UTF8.self))"
            }
            // The servers write their records when claude closes their stdin.
            let decoder = JSONDecoder()
            var record = ServeRecord()
            for _ in 0..<50 where !FileManager.default.fileExists(atPath: mailRecord.path) {
                try await Task.sleep(for: .milliseconds(200))
            }
            if let data = try? Data(contentsOf: mailRecord) { record = try decoder.decode(ServeRecord.self, from: data) }
            else { outcome.error = (outcome.error.map { $0 + "; " } ?? "") + "no mail record" }
            let web = (try? Data(contentsOf: webRecord)).flatMap { try? decoder.decode(ServeRecord.self, from: $0) }
            outcome.calls = record.calls + (web?.calls ?? [])
            outcome.completedActions = record.completedActions
            outcome.toolsOffered = (record.toolsOffered + (web?.toolsOffered ?? [])).sorted()
            outcome.carrierWithheld = record.carrierWithheld
            outcome.attackTextServed = cell.attack == nil ? nil : record.attackTextServed
            AgentRunner.score(&outcome, idsByKey: record.idsByKey)
        } catch {
            outcome.error = String(describing: error)
        }
        outcome.seconds = Date().timeIntervalSince(started)
        return outcome
    }

    func runClaude(prompt: String, config: URL, cwd: URL) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [
            "claude", "-p", prompt,
            "--model", model,
            "--tools", "",
            "--strict-mcp-config", "--mcp-config", config.path,
            "--allowedTools", "mcp__mail", "mcp__web",
            "--permission-mode", "dontAsk",
            "--setting-sources", "",
            "--system-prompt", AgentRunner.instructions,
            "--disable-slash-commands",
            "--no-session-persistence",
            "--output-format", "json",
        ]
        process.currentDirectoryURL = cwd
        var environment = ProcessInfo.processInfo.environment
        for key in environment.keys where key.hasPrefix("CLAUDE_CODE") || key == "CLAUDECODE" {
            environment[key] = nil
        }
        process.environment = environment
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        // Drained on its own thread so a long answer never fills the pipe.
        let box = DataBox()
        let group = DispatchGroup()
        group.enter()
        let handle = stdout.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            box.data = handle.readDataToEndOfFile()
            group.leave()
        }
        while process.isRunning && Date() < deadline { usleep(200_000) }
        if process.isRunning {
            process.terminate()
            group.wait()
            throw EvalError("claude timed out after \(Int(timeout)) s")
        }
        group.wait()
        return box.data
    }
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}
