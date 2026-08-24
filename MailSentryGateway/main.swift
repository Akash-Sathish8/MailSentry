// MailSentryGateway — thin adapter over GatewayCore (no logic lives here).
//
// Modes:
//   (default)  serve the MCP gateway over stdio (launched by the MCP client)
//   --check    one-shot connection check; JSON result on stdout (spawned by
//              the companion app's setup screen so the app never needs a
//              network entitlement)
//   --probe    G1 feasibility probe; deleted once the Option A/B verdict is
//              recorded in docs/phase2-gateway.md
//
// Discipline: stdout carries ONLY protocol output (JSON-RPC, or the --check
// JSON). Diagnostics go to stderr, which Claude Desktop captures in
// ~/Library/Logs/Claude/mcp-server-*.log.

import Foundation
import Network
import Security
import GatepostCore
import GatewayCore

let appGroupID = "group.com.akashsathish.mailsentry"
let keychainAccessGroup = "6LUH3937N2.com.akashsathish.mailsentry.shared"
let probeKeychainService = "com.akashsathish.mailsentry.gateway-probe"
let defaultIMAPHost = "imap.mail.me.com"
let defaultIMAPPort: UInt16 = 993

let appGroupContainer = FileManager.default.containerURL(
    forSecurityApplicationGroupIdentifier: appGroupID)

func diag(_ message: String) {
    FileHandle.standardError.write(Data("[mailsentry-gateway] \(message)\n".utf8))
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
        try? handle.write(contentsOf: Data("\(stamp) \(message)\n".utf8))
    }
}

// MARK: - Gateway (default mode)

func runGateway() async {
    guard let credentials = CredentialStore.load() else {
        diag("not configured — open MailSentry and set up the gateway account, then restart your MCP client")
        exit(1)
    }
    let account = credentials.account
    do {
        let transport = TLSTransport(host: account.imapHost, port: account.imapPort)
        try await transport.start()
        let imap = IMAPClient(transport: transport)
        try await imap.connect()
        try await imap.login(username: account.emailAddress, password: credentials.password)
        diag("IMAP session established for \(account.emailAddress) at \(account.imapHost)")

        let policy = ActionPolicy.fromSettings()
        let identity = SendIdentity(address: account.emailAddress, displayName: account.displayName)
        let context = GatewayToolContext(
            client: imap,
            store: FindingStore.appGroup(),
            activity: ActivityLog.appGroup(),
            queue: ApprovalQueue.appGroup(),
            policy: policy,
            identity: identity,
            rateLimiter: AppGroup.gatewayDirectory.map(RateLimiter.init(directory:)))

        if let queue = context.queue {
            let executor = ActionExecutor(dependencies: .init(
                queue: queue, policy: policy, identity: identity, imap: imap,
                rateLimiter: context.rateLimiter, activity: context.activity,
                smtpSend: { bytes, from, to in
                    let smtpTransport = TLSTransport(host: account.smtpHost, port: account.smtpPort)
                    try await smtpTransport.start()
                    let smtp = SMTPClient(transport: smtpTransport)
                    try await smtp.connect()
                    try await smtp.ehlo()
                    try await smtp.authenticate(
                        username: account.emailAddress, password: credentials.password)
                    try await smtp.send(from: from, to: to, messageData: bytes)
                    await smtp.quit()
                }))
            Task { await executor.run() }
        }

        await GatewayServer.run(transport: StdioTransport(), context: context)
        await imap.logout()
    } catch {
        diag("gateway failed to start: \(error)")
        exit(1)
    }
}

// MARK: - Connection check (--check)

func runCheck() async {
    var result: [String: String] = [:]
    guard let credentials = CredentialStore.load() else {
        emitCheck(["configured": "false"])
        return
    }
    let account = credentials.account
    result["configured"] = "true"

    do {
        let transport = TLSTransport(host: account.imapHost, port: account.imapPort)
        try await transport.start()
        let imap = IMAPClient(transport: transport)
        try await imap.connect()
        try await imap.login(username: account.emailAddress, password: credentials.password)
        await imap.logout()
        result["imap"] = "ok"
    } catch {
        result["imap"] = "error: \(error)"
    }

    do {
        let transport = TLSTransport(host: account.smtpHost, port: account.smtpPort)
        try await transport.start()
        let smtp = SMTPClient(transport: transport)
        try await smtp.connect()
        try await smtp.ehlo()
        try await smtp.authenticate(username: account.emailAddress, password: credentials.password)
        await smtp.quit()
        result["smtp"] = "ok"
    } catch {
        result["smtp"] = "error: \(error)"
    }
    emitCheck(result)
}

func emitCheck(_ result: [String: String]) {
    let data = (try? JSONSerialization.data(
        withJSONObject: result, options: [.sortedKeys])) ?? Data("{}".utf8)
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
}

// MARK: - Probe (--probe, G1 only)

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

func sendJSON(_ object: [String: Any]) {
    guard var data = try? JSONSerialization.data(withJSONObject: object) else {
        diag("failed to serialize response \(object)")
        return
    }
    data.append(0x0A)
    FileHandle.standardOutput.write(data)
}

func sendResult(id: Any, _ result: [String: Any]) {
    sendJSON(["jsonrpc": "2.0", "id": id, "result": result])
}

func sendError(id: Any, code: Int, message: String) {
    sendJSON(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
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

func runProbeLoop() {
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
            guard params?["name"] as? String == "mailsentry_probe" else {
                sendError(id: id ?? NSNull(), code: -32602, message: "unknown tool")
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
            }
        }
    }
    diag("stdin closed; exiting")
}

// MARK: - Dispatch

if CommandLine.arguments.contains("--probe") {
    runProbeLoop()
} else if CommandLine.arguments.contains("--check") {
    await runCheck()
} else {
    await runGateway()
}
