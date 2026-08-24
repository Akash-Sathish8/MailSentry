// G1 feasibility probe. Disposable by design: this file implements just enough
// of the MCP stdio protocol to prove four things from a process launched by
// Claude Desktop — the handshake itself, keychain-access-group reads, outbound
// TLS, and app-group writes. GatewayCore replaces this wholesale in G2.
//
// Discipline: stdout carries ONLY newline-delimited JSON-RPC. One stray print
// corrupts the stream and Claude Desktop drops the server. All diagnostics go
// to stderr (captured in ~/Library/Logs/Claude/mcp-server-*.log) and to
// <app-group>/Logs/gateway-probe.log.

import Foundation
import Network
import Security

let appGroupID = "group.com.akashsathish.mailsentry"
let keychainAccessGroup = "6LUH3937N2.com.akashsathish.mailsentry.shared"
let probeKeychainService = "com.akashsathish.mailsentry.gateway-probe"
let defaultIMAPHost = "imap.mail.me.com"
let defaultIMAPPort: UInt16 = 993

// MARK: - Diagnostics

let appGroupContainer = FileManager.default.containerURL(
    forSecurityApplicationGroupIdentifier: appGroupID)

func diag(_ message: String) {
    let line = "[gateway-probe] \(message)\n"
    FileHandle.standardError.write(Data(line.utf8))
    guard let container = appGroupContainer else { return }
    let logsDir = container.appendingPathComponent("Logs", isDirectory: true)
    let logURL = logsDir.appendingPathComponent("gateway-probe.log")
    try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
    if !FileManager.default.fileExists(atPath: logURL.path) {
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
    }
    if let handle = try? FileHandle(forWritingTo: logURL) {
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        let stamp = ISO8601DateFormatter().string(from: Date())
        try? handle.write(contentsOf: Data("\(stamp) \(line)".utf8))
    }
}

// MARK: - Probe checks

func launchContextReport() -> String {
    let env = ProcessInfo.processInfo.environment
    var lines: [String] = []
    lines.append("pid=\(getpid()) ppid=\(getppid())")
    lines.append("cwd=\(FileManager.default.currentDirectoryPath)")
    // HOME pointing into ~/Library/Containers/... is the cheap signal that the
    // sandbox actually applied to this process.
    lines.append("HOME=\(env["HOME"] ?? "<unset>")")
    lines.append("sandbox-container-id=\(env["APP_SANDBOX_CONTAINER_ID"] ?? "<unset>")")
    lines.append("executable=\(Bundle.main.executablePath ?? "<unknown>")")
    lines.append("app-group-container=\(appGroupContainer?.path ?? "<unresolved>")")
    return lines.joined(separator: "\n")
}

func keychainCheck() -> String {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: probeKeychainService,
        kSecAttrAccessGroup as String: keychainAccessGroup,
        kSecUseDataProtectionKeychain as String: true,
        kSecReturnData as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    switch status {
    case errSecSuccess:
        let count = (item as? Data)?.count ?? 0
        return "keychain: PASS — read \(count) bytes from access group \(keychainAccessGroup)"
    case errSecItemNotFound:
        // The entitlement worked (we were allowed to search the group); only
        // the seed item is missing. Distinct from a real entitlement failure.
        return "keychain: SEED MISSING — access group reachable but no item; launch MailSentry once to seed, then re-run"
    case errSecMissingEntitlement:
        return "keychain: FAIL — errSecMissingEntitlement (-34018): access group not in this process's entitlements/profile"
    default:
        return "keychain: FAIL — OSStatus \(status)"
    }
}

func appGroupCheck() -> String {
    guard let container = appGroupContainer else {
        return "app-group: FAIL — containerURL returned nil (entitlement missing or denied)"
    }
    let dir = container.appendingPathComponent("Logs", isDirectory: true)
    let nonce = UUID().uuidString
    let url = dir.appendingPathComponent("gateway-probe-nonce.txt")
    do {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(nonce.utf8).write(to: url, options: .atomic)
        let readBack = try String(contentsOf: url, encoding: .utf8)
        try FileManager.default.removeItem(at: url)
        return readBack == nonce
            ? "app-group: PASS — wrote and read back nonce in \(container.path)"
            : "app-group: FAIL — read-back mismatch"
    } catch {
        return "app-group: FAIL — \(error)"
    }
}

func tlsCheck(host: String, port: UInt16) -> String {
    guard let nwPort = NWEndpoint.Port(rawValue: port) else {
        return "tls: FAIL — invalid port \(port)"
    }
    let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tls)
    let done = DispatchSemaphore(value: 0)
    // Written from the connection's queue, read only after the semaphore — no race.
    var result = "tls: FAIL — timed out after 10s (state never reached ready/failed)"
    let queue = DispatchQueue(label: "probe.tls")

    connection.stateUpdateHandler = { state in
        switch state {
        case .ready:
            connection.receive(minimumIncompleteLength: 1, maximumLength: 256) { data, _, _, error in
                if let data, let greeting = String(data: data, encoding: .utf8) {
                    let trimmed = greeting.trimmingCharacters(in: .whitespacesAndNewlines)
                    result = "tls: PASS — connected to \(host):\(port), greeting: \(String(trimmed.prefix(80)))"
                } else if let error {
                    result = "tls: PARTIAL — TLS ready but greeting read failed: \(error)"
                } else {
                    result = "tls: PARTIAL — TLS ready, no greeting bytes"
                }
                done.signal()
            }
        case .failed(let error):
            result = "tls: FAIL — \(error)"
            done.signal()
        case .waiting(let error):
            // .waiting loops forever on sandbox network denial; surface it.
            diag("tls state waiting: \(error)")
        default:
            break
        }
    }
    connection.start(queue: queue)
    _ = done.wait(timeout: .now() + 10)
    connection.cancel()
    return result
}

func runProbe(arguments: [String: Any]) -> String {
    let host = arguments["host"] as? String ?? defaultIMAPHost
    let port = (arguments["port"] as? Int).flatMap { UInt16(exactly: $0) } ?? defaultIMAPPort
    let report = """
    MailSentry gateway probe results
    --- launch context ---
    \(launchContextReport())
    --- checks ---
    \(keychainCheck())
    \(appGroupCheck())
    \(tlsCheck(host: host, port: port))
    """
    diag("probe run complete:\n\(report)")
    return report
}

// MARK: - Minimal JSON-RPC over stdio

func send(_ object: [String: Any]) {
    guard var data = try? JSONSerialization.data(withJSONObject: object) else {
        diag("failed to serialize response \(object)")
        return
    }
    data.append(0x0A)
    FileHandle.standardOutput.write(data)
}

func sendResult(id: Any, _ result: [String: Any]) {
    send(["jsonrpc": "2.0", "id": id, "result": result])
}

func sendError(id: Any, code: Int, message: String) {
    send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
}

let probeToolDescriptor: [String: Any] = [
    "name": "mailsentry_probe",
    "description": "Runs MailSentry gateway feasibility checks (keychain access group, app group, outbound TLS) and returns a report.",
    "inputSchema": [
        "type": "object",
        "properties": [
            "host": ["type": "string", "description": "IMAP host for the TLS check (default \(defaultIMAPHost))"],
            "port": ["type": "integer", "description": "Port for the TLS check (default \(defaultIMAPPort))"],
        ],
    ],
]

diag("probe started\n\(launchContextReport())")

while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty else { continue }
    guard let data = line.data(using: .utf8),
          let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
        diag("unparseable line (\(line.count) chars)")
        continue
    }
    let method = message["method"] as? String
    let id = message["id"]

    switch method {
    case "initialize":
        let params = message["params"] as? [String: Any]
        let requestedVersion = params?["protocolVersion"] as? String ?? "2025-06-18"
        diag("initialize from client: \(params?["clientInfo"] ?? "<none>")")
        sendResult(id: id ?? NSNull(), [
            "protocolVersion": requestedVersion,
            "capabilities": ["tools": [String: Any]()],
            "serverInfo": ["name": "mailsentry-gateway-probe", "version": "0.1.0"],
        ])
    case "notifications/initialized", "notifications/cancelled":
        break
    case "ping":
        sendResult(id: id ?? NSNull(), [:])
    case "tools/list":
        sendResult(id: id ?? NSNull(), ["tools": [probeToolDescriptor]])
    case "tools/call":
        let params = message["params"] as? [String: Any]
        let toolName = params?["name"] as? String
        guard toolName == "mailsentry_probe" else {
            sendError(id: id ?? NSNull(), code: -32602, message: "unknown tool \(toolName ?? "<nil>")")
            continue
        }
        let report = runProbe(arguments: params?["arguments"] as? [String: Any] ?? [:])
        sendResult(id: id ?? NSNull(), [
            "content": [["type": "text", "text": report]],
            "isError": false,
        ])
    default:
        if let id {
            sendError(id: id, code: -32601, message: "method not found: \(method ?? "<nil>")")
        } else {
            diag("ignoring notification \(method ?? "<nil>")")
        }
    }
}

diag("stdin closed; exiting")
