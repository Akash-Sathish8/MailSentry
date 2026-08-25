// MailSentryGateway — thin adapter over GatewayCore (no logic lives here).
//
// Modes:
//   (default)  serve the MCP gateway over stdio (launched by the MCP client)
//   --check    one-shot connection check; JSON result on stdout (spawned by
//              the companion app's setup screen so the app never needs a
//              network entitlement)
//
// Shape validated by the G1 probe (2026-08-24, findings in
// docs/phase2-gateway.md): a Claude-Desktop-launched sandboxed helper reaches
// the shared keychain group, the app group, and outbound TLS.
//
// Discipline: stdout carries ONLY protocol output (JSON-RPC, or the --check
// JSON). Diagnostics go to stderr, which Claude Desktop captures in
// ~/Library/Logs/Claude/mcp-server-*.log.

import Foundation
import Security
import GatepostCore
import GatewayCore

func diag(_ message: String) {
    FileHandle.standardError.write(Data("[mailsentry-gateway] \(message)\n".utf8))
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
        // The single fail-open surface for the private-alias channel: read
        // tools filter only when this is supplied, and here it always is.
        let attribution = AddressAttribution.fromSettings(
            defaultMainAddress: account.emailAddress)
        let context = GatewayToolContext(
            client: imap,
            store: FindingStore.appGroup(),
            activity: ActivityLog.appGroup(),
            queue: ApprovalQueue.appGroup(),
            policy: policy,
            identity: identity,
            rateLimiter: AppGroup.gatewayDirectory.map(RateLimiter.init(directory:)),
            attribution: attribution)

        if let queue = context.queue {
            // The executor dials its own IMAP session per action — sharing
            // the tool-call client would let a concurrent tool's EXAMINE
            // retarget an approved mutation (actor reentrancy).
            let executor = ActionExecutor(dependencies: .init(
                queue: queue, policy: policy, identity: identity,
                imapSession: {
                    let transport = TLSTransport(host: account.imapHost, port: account.imapPort)
                    try await transport.start()
                    let session = IMAPClient(transport: transport)
                    try await session.connect()
                    try await session.login(
                        username: account.emailAddress, password: credentials.password)
                    return session
                },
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

// MARK: - Mirror mode (M0: launchd-context probe; the real loop lands in M4)

// G1 proved keychain/app group/TLS from a Claude-Desktop-spawned process.
// launchd is a different launch context, so phase 3 re-proves all three
// before anything builds on it. Probe code is deleted after the verdict,
// same as G1.
func runMirrorProbe() async {
    var lines: [String] = ["MailSentry mirror probe (launchd context)"]
    let env = ProcessInfo.processInfo.environment
    lines.append("pid=\(getpid()) ppid=\(getppid()) mode=\(env["MAILSENTRY_MODE"] ?? "<unset>")")
    lines.append("HOME=\(env["HOME"] ?? "<unset>")")
    lines.append("sandbox-container-id=\(env["APP_SANDBOX_CONTAINER_ID"] ?? "<unset>")")

    // Keychain: querying the gateway-account slot proves the access group is
    // reachable even when no item exists yet (item-not-found is a PASS for
    // the entitlement, distinct from errSecMissingEntitlement).
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: CredentialStore.service,
        kSecAttrAccessGroup as String: CredentialStore.accessGroup,
        kSecUseDataProtectionKeychain as String: true,
        kSecReturnData as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    switch SecItemCopyMatching(query as CFDictionary, &item) {
    case errSecSuccess:
        lines.append("keychain: PASS (account item read, \((item as? Data)?.count ?? 0) bytes)")
    case errSecItemNotFound:
        lines.append("keychain: PASS (access group reachable; no account saved yet)")
    case errSecMissingEntitlement:
        lines.append("keychain: FAIL errSecMissingEntitlement (-34018)")
    case let status:
        lines.append("keychain: FAIL OSStatus \(status)")
    }

    if let container = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: AppGroup.identifier) {
        let dir = container.appendingPathComponent("Logs", isDirectory: true)
        let nonce = UUID().uuidString
        let url = dir.appendingPathComponent("mirror-probe-nonce.txt")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(nonce.utf8).write(to: url, options: .atomic)
            let back = try String(contentsOf: url, encoding: .utf8)
            try FileManager.default.removeItem(at: url)
            lines.append(back == nonce ? "app-group: PASS" : "app-group: FAIL (read-back mismatch)")
        } catch {
            lines.append("app-group: FAIL \(error)")
        }
    } else {
        lines.append("app-group: FAIL (container unresolved)")
    }

    do {
        let transport = TLSTransport(host: "imap.mail.me.com", port: 993)
        try await transport.start(timeoutSeconds: 10)
        if let greeting = try await transport.receive() {
            let text = String(decoding: greeting.prefix(60), as: UTF8.self)
            lines.append("tls: PASS (greeting: \(text.trimmingCharacters(in: .whitespacesAndNewlines)))")
        } else {
            lines.append("tls: PARTIAL (connected, no greeting)")
        }
        await transport.close()
    } catch {
        lines.append("tls: FAIL \(error)")
    }

    let report = lines.joined(separator: "\n")
    diag(report)
    if let container = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: AppGroup.identifier) {
        let logURL = container.appendingPathComponent("Logs/mirror-probe.log")
        let stamp = ISO8601DateFormatter().string(from: Date())
        let entry = Data("\(stamp)\n\(report)\n---\n".utf8)
        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: entry)
        } else {
            try? entry.write(to: logURL)
        }
    }
}

// MARK: - Dispatch

let mirrorMode = CommandLine.arguments.contains("--mirror")
    || ProcessInfo.processInfo.environment["MAILSENTRY_MODE"] == "mirror"

if mirrorMode {
    await runMirrorProbe()
} else if CommandLine.arguments.contains("--check") {
    await runCheck()
} else {
    await runGateway()
}
