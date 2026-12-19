// MailSentryGateway — thin adapter over GatewayCore (no logic lives here).
//
// Modes:
//   (default)       serve the MCP gateway over stdio (launched by the MCP client)
//   --check         one-shot gateway-account check; JSON on stdout (spawned by
//                   the companion app's setup screens so the app never needs a
//                   network entitlement)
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
import GatepostSemantic
import GatewayCore

func diag(_ message: String) {
    FileHandle.standardError.write(Data("[mailsentry-gateway] \(message)\n".utf8))
}

// MARK: - Gateway (default mode)

func runGateway() async {
    let settings = Settings()
    let credentials = CredentialStore.load()
    let readsFromServer = settings.gatewayReadsFromServer

    // Reads: the extension's scrubbed store by default (no password, no
    // network); the mail server only when the user chose that in Settings.
    var imap: IMAPClient?
    if readsFromServer {
        guard let credentials else {
            diag("server reads are on but no account is set up — open MailSentry, then restart your MCP client")
            exit(1)
        }
        let account = credentials.account
        do {
            let transport = TLSTransport(host: account.imapHost, port: account.imapPort)
            try await transport.start()
            let session = IMAPClient(transport: transport)
            try await session.connect()
            try await session.login(username: account.emailAddress, password: credentials.password)
            diag("IMAP session established for \(account.emailAddress) at \(account.imapHost)")
            imap = session
        } catch {
            diag("gateway failed to start: \(error)")
            exit(1)
        }
    } else {
        diag("serving mail from MailSentry's on-device store (no server session)")
    }

    let messages = readsFromServer ? nil : MessageStore.appGroup()
    if !readsFromServer, settings.agentMainAddress == nil {
        diag("no main address set — agents will see no mail until you choose one in MailSentry")
    }

    // Actions need the account; without one the action tools are not offered.
    let account = credentials?.account
    let policy = ActionPolicy.fromSettings()
    let identity = account.map {
        SendIdentity(address: $0.emailAddress, displayName: $0.displayName)
    }
    // The single fail-open surface for the private-alias channel on the
    // server path: read tools filter only when this is supplied, and here it
    // always is. (The store path filtered when the extension stored mail.)
    let attribution = (settings.agentMainAddress ?? account?.emailAddress)
        .map { AddressAttribution(mainAddress: $0) }
    let context = GatewayToolContext(
        client: imap,
        messages: messages,
        classifier: OnDeviceInjectionClassifier.unavailableReason() == nil
            ? OnDeviceInjectionClassifier() : nil,
        // Plan §3: requesting tools only while the user has allowed agent
        // actions in the app (signed unlock, time and count limited).
        actionsAllowed: {
            ActionUnlockStore.appGroup()?.active(
                verifier: ActionSigningKey.load(), queue: ApprovalQueue.appGroup()) != nil
        },
        store: FindingStore.appGroup(),
        activity: ActivityLog.appGroup(),
        queue: credentials == nil ? nil : ApprovalQueue.appGroup(),
        policy: policy,
        identity: identity,
        rateLimiter: AppGroup.gatewayDirectory.map(RateLimiter.init(directory:)),
        attribution: attribution)

    if let queue = context.queue, let credentials, let identity {
        let executor = makeActionExecutor(
            queue: queue, policy: policy, identity: identity,
            account: credentials.account, password: credentials.password,
            rateLimiter: context.rateLimiter, activity: context.activity)
        Task { await executor.run() }
    }

    await GatewayServer.run(transport: StdioTransport(), context: context)
    await imap?.logout()
}

// MARK: - Action executor (shared by the gateway session and the sweep)

/// The executor dials its own IMAP session per action — sharing a tool-call
/// client would let a concurrent tool's EXAMINE retarget an approved mutation
/// (actor reentrancy).
func makeActionExecutor(
    queue: ApprovalQueue, policy: ActionPolicy, identity: SendIdentity,
    account: GatewayAccount, password: String,
    rateLimiter: RateLimiter?, activity: ActivityLog?
) -> ActionExecutor {
    ActionExecutor(dependencies: .init(
        queue: queue, policy: policy, identity: identity,
        imapSession: {
            let transport = TLSTransport(host: account.imapHost, port: account.imapPort)
            try await transport.start()
            let session = IMAPClient(transport: transport)
            try await session.connect()
            try await session.login(
                username: account.emailAddress, password: password)
            return session
        },
        rateLimiter: rateLimiter, activity: activity,
        messages: MessageStore.appGroup(),
        approvalCheck: .signed(key: { ActionSigningKey.load() }),
        smtpSend: { bytes, from, to in
            let smtpTransport = TLSTransport(host: account.smtpHost, port: account.smtpPort)
            try await smtpTransport.start()
            let smtp = SMTPClient(transport: smtpTransport)
            try await smtp.connect()
            try await smtp.ehlo()
            try await smtp.authenticate(
                username: account.emailAddress, password: password)
            try await smtp.send(from: from, to: to, messageData: bytes)
            await smtp.quit()
        }))
}

/// One pass over approved actions, fired by the companion app right after an
/// approval so decisions execute even when no MCP session is alive. Racing a
/// live session's poll loop is safe: claimForExecution is O_EXCL, exactly one
/// process wins each action.
func runExecutorSweep() async {
    guard let credentials = CredentialStore.load(),
          let queue = ApprovalQueue.appGroup() else {
        diag("sweep: not configured")
        exit(0)
    }
    let account = credentials.account
    let executor = makeActionExecutor(
        queue: queue,
        policy: ActionPolicy.fromSettings(),
        identity: SendIdentity(
            address: account.emailAddress, displayName: account.displayName),
        account: account, password: credentials.password,
        rateLimiter: AppGroup.gatewayDirectory.map(RateLimiter.init(directory:)),
        activity: ActivityLog.appGroup())
    await executor.processApprovedOnce()
    exit(0)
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

// MARK: - Dispatch

// Pre-release builds registered launchd agents that ran this binary with
// MAILSENTRY_MODE set. A stale registration must not fall through to the
// gateway and log in to the user's mailbox on a timer.
if ProcessInfo.processInfo.environment["MAILSENTRY_MODE"] != nil {
    exit(0)
} else if CommandLine.arguments.contains("--check") {
    await runCheck()
} else if let request = claimCheckRequest() {
    if request.mode == "executor-sweep" {
        await runExecutorSweep()
    } else {
        await runCheck(token: request.token)
    }
} else {
    await runGateway()
}
