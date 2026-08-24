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

// MARK: - Dispatch

if CommandLine.arguments.contains("--check") {
    await runCheck()
} else {
    await runGateway()
}
