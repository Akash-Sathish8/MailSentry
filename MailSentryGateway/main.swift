// MailSentryGateway — thin adapter over GatewayCore (no logic lives here).
//
// Modes:
//   (default)       serve the MCP gateway over stdio (launched by the MCP client)
//   mirror          one safe-mailbox mirror cycle, then exit (launchd, 60 s)
//   imapd           long-running localhost IMAP server for the safe mailbox
//                   (launchd, KeepAlive)
//   --check         one-shot gateway-account check; JSON on stdout (spawned by
//                   the companion app's setup screens so the app never needs a
//                   network entitlement)
//   --check-local   one-shot health check of the running imapd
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

func runCheck(token: String? = nil) async {
    var result: [String: String] = [:]
    guard let credentials = CredentialStore.load() else {
        emitCheck(["configured": "false"], token: token)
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
    emitCheck(result, token: token)
}

func emitCheck(_ result: [String: String], token: String? = nil) {
    var result = result
    // A tokened check came from the companion app, which has no pipe to us:
    // it cannot posix_spawn this helper (a sandboxed parent spawning a child
    // that needs its own sandbox container trips libsecinit) and
    // LaunchServices strips a sandboxed caller's launch arguments. Results
    // go back through the app group, tagged for correlation.
    if let token { result["token"] = token }
    let data = (try? JSONSerialization.data(
        withJSONObject: result, options: [.sortedKeys])) ?? Data("{}".utf8)
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
    if result["token"] != nil, let dir = AppGroup.gatewayDirectory {
        try? data.write(
            to: dir.appendingPathComponent("check-result.json"), options: .atomic)
    }
}

// MARK: - Check requests from the companion app

/// Settings checks arrive as a request file in the app group (see emitCheck
/// for why arguments cannot carry them). Claim is atomic (rename), requests
/// expire after 15 seconds, and a helper whose stdin is a pipe NEVER claims
/// one: an MCP client attaches a pipe, a LaunchServices launch gets the null
/// device, so a real agent session can't be hijacked into a one-shot check.
struct CheckRequest {
    var mode: String
    var token: String
}

func claimCheckRequest() -> CheckRequest? {
    var status = stat()
    guard fstat(0, &status) == 0, (status.st_mode & S_IFMT) != S_IFIFO else { return nil }
    guard let dir = AppGroup.gatewayDirectory else { return nil }
    let request = dir.appendingPathComponent("check-request.json")
    let claimed = dir.appendingPathComponent(
        "check-request.claimed-\(ProcessInfo.processInfo.processIdentifier)")
    guard (try? FileManager.default.moveItem(at: request, to: claimed)) != nil else { return nil }
    defer { try? FileManager.default.removeItem(at: claimed) }
    guard let data = try? Data(contentsOf: claimed),
          let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let mode = dict["mode"] as? String,
          let token = dict["token"] as? String,
          let requestedAt = dict["requestedAt"] as? Double,
          abs(Date().timeIntervalSince1970 - requestedAt) < 15
    else { return nil }
    return CheckRequest(mode: mode, token: token)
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
    // and displays it itself (it can read the keychain slot), and the helper
    // self-heals at the next interval.
    guard let source = CredentialStore.load() else {
        diag("mirror: not configured (no gateway account)")
        exit(0)
    }
    guard let stateStore = MirrorStateStore.appGroup(),
          let mailStore = LocalMailStore.appGroup() else {
        diag("mirror: app group stores unavailable")
        exit(0)
    }

    let sourceAccount = source.account
    let sourcePassword = source.password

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
        destinationSession: { mailStore },
        destinationAddress: "notice@mailsentry.local",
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

// MARK: - Local safe-mailbox IMAP server (imapd mode)

/// Long-running launchd agent (KeepAlive): serves the local safe mailbox to
/// agents on 127.0.0.1. A port conflict must NOT exit nonzero — KeepAlive
/// would trip launchd's crashed-service throttling — so binding retries
/// in-process with backoff, and the error is app-visible via imapd-state.json.
func runIMAPD() async {
    guard let gatewayDir = AppGroup.gatewayDirectory,
          let mailStore = LocalMailStore.appGroup(),
          let stateStore = LocalServerStateStore.appGroup() else {
        diag("imapd: app group unavailable")
        exit(0)
    }
    guard let lock = FileLock(url: gatewayDir.appendingPathComponent("imapd.lock")),
          lock.tryAcquire() else {
        diag("imapd: another instance is running")
        exit(0)
    }

    let port = Settings().mirrorLocalPort
    let listener = TCPServerListener(
        configuration: .init(port: port),
        onConnection: { transport in
            Task {
                let session = IMAPServerSession(
                    transport: transport, store: mailStore,
                    verifyCredentials: { username, password in
                        // Re-read per attempt: password rotation applies
                        // without an imapd restart.
                        guard let saved = CredentialStore.loadLocalIMAP() else { return false }
                        return CredentialStore.constantTimeEquals(saved.username, username)
                            && CredentialStore.constantTimeEquals(saved.password, password)
                    })
                await session.run()
            }
        })

    signal(SIGTERM, SIG_IGN)
    let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
    sigterm.setEventHandler {
        listener.stop()
        exit(0)
    }
    sigterm.resume()

    while true {
        do {
            try await listener.start()
            try? stateStore.save(LocalServerState(
                port: Int(port), startedAt: Date(),
                pid: Int(ProcessInfo.processInfo.processIdentifier)))
            diag("imapd: listening on 127.0.0.1:\(port)")
            break
        } catch {
            try? stateStore.save(LocalServerState(port: Int(port), lastError: "\(error)"))
            diag("imapd: bind failed (\(error)); retrying in 30s")
            try? await Task.sleep(nanoseconds: 30_000_000_000)
        }
    }

    // Park; accepted connections run in their own tasks until SIGTERM.
    while true {
        try? await Task.sleep(nanoseconds: 3_600_000_000_000)
    }
}

// MARK: - Local server check (--check-local)

/// One-shot health check of the running imapd, spawned by the Safe Mailbox
/// settings screen: dials 127.0.0.1, logs in with the stored credentials,
/// EXAMINEs INBOX. Same JSON contract as --check.
func runCheckLocal(token: String? = nil) async {
    guard let credentials = CredentialStore.loadLocalIMAP() else {
        emitCheck(["configured": "false"], token: token)
        return
    }
    var result: [String: String] = ["configured": "true"]
    do {
        let transport = TCPTransport(host: "127.0.0.1", port: Settings().mirrorLocalPort)
        try await transport.start(timeoutSeconds: 5)
        let imap = IMAPClient(transport: transport)
        try await imap.connect()
        try await imap.login(username: credentials.username, password: credentials.password)
        let mailbox = try await imap.examine("INBOX")
        await imap.logout()
        result["imap"] = "ok"
        result["messages"] = String(mailbox.exists ?? 0)
    } catch {
        result["imap"] = "error: \(error)"
    }
    emitCheck(result, token: token)
}

// MARK: - Dispatch

let mirrorMode = CommandLine.arguments.contains("--mirror")
    || ProcessInfo.processInfo.environment["MAILSENTRY_MODE"] == "mirror"
let imapdMode = CommandLine.arguments.contains("--imapd")
    || ProcessInfo.processInfo.environment["MAILSENTRY_MODE"] == "imapd"

if mirrorMode {
    await runMirror()
} else if imapdMode {
    await runIMAPD()
} else if CommandLine.arguments.contains("--check-local") {
    await runCheckLocal()
} else if CommandLine.arguments.contains("--check") {
    await runCheck()
} else if let request = claimCheckRequest() {
    if request.mode == "check-local" {
        await runCheckLocal(token: request.token)
    } else {
        await runCheck(token: request.token)
    }
} else {
    await runGateway()
}
