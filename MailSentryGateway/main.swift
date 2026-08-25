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

// MARK: - Mirror mode (one cycle per launchd spawn)

/// launchd spawns this every 60 s (StartInterval); one cycle, then exit.
/// Every handled path exits 0 — StartInterval reruns regardless of status,
/// and repeated nonzero exits can trip launchd's crashed-service throttling.
/// The app-visible error channel is `MirrorState.lastError`, not exit codes.
func runMirror() async {
    guard let gatewayDir = AppGroup.gatewayDirectory else {
        diag("mirror: app group container unresolved")
        exit(0)
    }
    // Overlap from a slow previous cycle is normal under StartInterval=60,
    // not an error worth logging into the activity stream.
    guard let lock = FileLock(url: gatewayDir.appendingPathComponent("mirror.lock")),
          lock.tryAcquire() else {
        diag("mirror: previous cycle still running")
        exit(0)
    }
    // Registered-but-unconfigured is a transient setup state; the app derives
    // and displays it itself (it can read both keychain slots), and the
    // helper self-heals at the next interval.
    guard let source = CredentialStore.load() else {
        diag("mirror: not configured (no gateway account)")
        exit(0)
    }
    guard let mirror = CredentialStore.loadMirrorDestination() else {
        diag("mirror: not configured (no safe-mailbox destination)")
        exit(0)
    }
    guard let stateStore = MirrorStateStore.appGroup() else {
        diag("mirror: state store unavailable")
        exit(0)
    }

    // Runtime guard, independent of setup validation (spec rule): a
    // destination that IS the source would loop mail into itself. Halt
    // app-visibly; never mirror.
    if AddressAttribution.canonical(source.account.emailAddress)
        == AddressAttribution.canonical(mirror.destination.emailAddress) {
        var state = stateStore.load() ?? MirrorState()
        state.lastError =
            "The safe mailbox is the same account as your mail account. Mirroring is stopped."
        state.lastCycleAt = Date()
        try? stateStore.save(state)
        diag("mirror: halted — source == destination")
        exit(0)
    }

    let sourceAccount = source.account
    let sourcePassword = source.password
    let destination = mirror.destination
    let destinationPassword = mirror.password

    let engine = MirrorEngine(dependencies: .init(
        sourceSession: {
            let transport = TLSTransport(host: sourceAccount.imapHost, port: sourceAccount.imapPort)
            try await transport.start()
            let client = IMAPClient(transport: transport)
            try await client.connect()
            try await client.login(
                username: sourceAccount.emailAddress, password: sourcePassword)
            return client
        },
        destinationSession: {
            let transport = TLSTransport(host: destination.imapHost, port: destination.imapPort)
            try await transport.start()
            let client = IMAPClient(transport: transport)
            try await client.connect()
            try await client.login(
                username: destination.emailAddress, password: destinationPassword)
            return client
        },
        destinationAddress: destination.emailAddress,
        state: stateStore,
        attribution: AddressAttribution.fromSettings(
            defaultMainAddress: sourceAccount.emailAddress),
        activity: ActivityLog.mirrorAppGroup(),
        findings: FindingStore.appGroup()))

    let outcome = await engine.runCycle()
    diag("mirror: cycle done mirrored=\(outcome.mirrored) private=\(outcome.keptPrivate) "
        + "skipped=\(outcome.skipped) stubs=\(outcome.stubs)"
        + (outcome.haltError.map { " halt=\($0)" } ?? ""))
    lock.release()
    exit(0)
}

// MARK: - Mirror connection check (--check-mirror)

/// One-shot destination-slot check, spawned by the Safe Mailbox settings
/// screen the same way --check serves the Gateway screen.
func runCheckMirror() async {
    guard let mirror = CredentialStore.loadMirrorDestination() else {
        emitCheck(["configured": "false"])
        return
    }
    var result: [String: String] = ["configured": "true"]
    do {
        let transport = TLSTransport(
            host: mirror.destination.imapHost, port: mirror.destination.imapPort)
        try await transport.start()
        let imap = IMAPClient(transport: transport)
        try await imap.connect()
        try await imap.login(
            username: mirror.destination.emailAddress, password: mirror.password)
        await imap.logout()
        result["imap"] = "ok"
    } catch {
        result["imap"] = "error: \(error)"
    }
    emitCheck(result)
}

// MARK: - Dispatch

let mirrorMode = CommandLine.arguments.contains("--mirror")
    || ProcessInfo.processInfo.environment["MAILSENTRY_MODE"] == "mirror"

if mirrorMode {
    await runMirror()
} else if CommandLine.arguments.contains("--check-mirror") {
    await runCheckMirror()
} else if CommandLine.arguments.contains("--check") {
    await runCheck()
} else {
    await runGateway()
}
