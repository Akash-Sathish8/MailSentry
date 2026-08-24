import Foundation
import Testing
@testable import GatewayCore

/// Test-only tool with a stable descriptor; the mcp fixtures encode its exact
/// name/description/schema.
struct EchoTool: MCPTool {
    let name = "echo"
    let description = "Echoes back the provided text."
    let inputSchema: JSONValue = [
        "type": "object",
        "properties": [
            "text": ["type": "string", "description": "Text to echo back."]
        ],
        "required": ["text"],
    ]

    func call(arguments: JSONValue) async -> ToolResult {
        guard let text = arguments["text"]?.stringValue else {
            return .error("missing required argument: text")
        }
        return .text(text)
    }
}

func mcpFixture(_ name: String) throws -> String {
    guard let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/mcp"),
          let data = try? Data(contentsOf: url)
    else {
        throw NSError(domain: "fixtures", code: 1, userInfo: [NSLocalizedDescriptionKey: "missing fixture \(name)"])
    }
    return String(decoding: data, as: UTF8.self)
}

/// Replays a `> ` / `< ` exchange fixture against a fresh server. Responses
/// are compared as JSONValue trees, so key order in fixtures is free.
func runExchange(_ fixtureName: String) async throws {
    let server = MCPServer(name: "test-server", version: "0.0.1", tools: [EchoTool()])
    var pending: [JSONValue] = []

    for (index, rawLine) in try mcpFixture(fixtureName).split(separator: "\n").enumerated() {
        let line = String(rawLine)
        let lineNumber = index + 1
        if line.hasPrefix("> ") {
            guard let output = await server.handle(line: Data(line.dropFirst(2).utf8)) else { continue }
            guard let parsed = JSONValue.parse(output) else {
                Issue.record("unparseable server output after line \(lineNumber) of \(fixtureName)")
                return
            }
            pending.append(parsed)
        } else if line.hasPrefix("< ") {
            guard let expected = JSONValue.parse(Data(line.dropFirst(2).utf8)) else {
                Issue.record("unparseable expectation at line \(lineNumber) of \(fixtureName)")
                return
            }
            guard !pending.isEmpty else {
                Issue.record("no response to match expectation at line \(lineNumber) of \(fixtureName)")
                return
            }
            let actual = pending.removeFirst()
            #expect(
                actual == expected,
                "line \(lineNumber) of \(fixtureName): got \(String(decoding: actual.encoded(), as: UTF8.self))")
        }
        // Comment lines (#) and blanks are ignored.
    }
    #expect(pending.isEmpty, "\(fixtureName): server sent \(pending.count) unexpected response(s)")
}

@Suite struct MCPServerFixtureTests {
    @Test(arguments: [
        "001-initialize.jsonl",
        "002-tools-list.jsonl",
        "003-tool-call.jsonl",
        "004-parse-error.jsonl",
        "005-unknown-method.jsonl",
        "006-request-before-initialize.jsonl",
        "007-batch-rejected.jsonl",
    ])
    func exchange(fixture: String) async throws {
        try await runExchange(fixture)
    }
}

@Suite struct LineFramerTests {
    @Test func assemblesLinesAcrossChunkBoundaries() throws {
        var framer = LineFramer()
        #expect(try framer.append(Data("{\"a\":".utf8)).isEmpty)
        let lines = try framer.append(Data("1}\n{\"b\":2}\n{\"c\"".utf8))
        #expect(lines == [Data("{\"a\":1}".utf8), Data("{\"b\":2}".utf8)])
        #expect(try framer.append(Data(":3}\n".utf8)) == [Data("{\"c\":3}".utf8)])
    }

    @Test func stripsCarriageReturns() throws {
        var framer = LineFramer()
        #expect(try framer.append(Data("hello\r\nworld\r\n".utf8)) == [Data("hello".utf8), Data("world".utf8)])
    }

    @Test func oversizedLineThrowsAndRecovers() throws {
        var framer = LineFramer()
        let oversized = Data(repeating: 0x61, count: LineFramer.maxLineLength + 1)
        #expect(throws: LineFramer.LineTooLongError.self) {
            _ = try framer.append(oversized)
        }
        // The buffer must reset so the stream can continue afterwards.
        #expect(try framer.append(Data("ok\n".utf8)) == [Data("ok".utf8)])
    }

    @Test func framingAppendsNewline() {
        #expect(LineFramer.frame(Data("x".utf8)) == Data("x\n".utf8))
    }
}

@Suite struct MCPServeLoopTests {
    @Test func servesAcrossArbitraryChunkBoundaries() async throws {
        let input = Data("""
        {"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}
        {"jsonrpc":"2.0","method":"notifications/initialized"}
        {"jsonrpc":"2.0","id":1,"method":"ping"}

        """.utf8)
        // 7-byte chunks put boundaries inside tokens, keys, and newlines.
        let chunks = stride(from: 0, to: input.count, by: 7).map { start in
            input.subdata(in: start..<min(start + 7, input.count))
        }
        let transport = InMemoryTransport(chunks: chunks)
        let server = MCPServer(name: "test-server", version: "0.0.1", tools: [EchoTool()])
        await server.serve(transport: transport)

        let frames = await transport.sentFrames()
        #expect(frames.count == 2)
        for frame in frames {
            #expect(frame.last == 0x0A)
        }
        let ids = frames.compactMap { JSONValue.parse($0.dropLast())?["id"]?.intValue }
        #expect(ids == [0, 1])
    }
}
