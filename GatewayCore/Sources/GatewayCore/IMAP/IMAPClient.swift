import Foundation

/// Minimal IMAP4rev1 client over a `StreamTransport`. Read paths are
/// non-mutating by construction: mailboxes are opened with EXAMINE and bodies
/// fetched with BODY.PEEK[], so scanning never sets \Seen. Command timeouts
/// bound every await; oversized messages are refused before the fetch.
public actor IMAPClient {
    public struct Configuration: Sendable {
        public var commandTimeoutSeconds: Double = 30
        /// Refuse bodies larger than this before fetching (GatepostCore's own
        /// part-size caps still apply during parsing).
        public var maxBodyBytes = 15 * 1024 * 1024
        public init() {}
    }

    private let transport: any StreamTransport
    private let configuration: Configuration
    private var assembler = IMAPFrameAssembler()
    private var pendingResponses: [IMAPResponse] = []
    private var tagNumber = 0
    public private(set) var capabilities: Set<String> = []
    public private(set) var selected: SelectedMailbox?

    public init(transport: any StreamTransport, configuration: Configuration = Configuration()) {
        self.transport = transport
        self.configuration = configuration
    }

    // MARK: - Session

    /// Reads the greeting. Untagged OK (possibly carrying [CAPABILITY ...]);
    /// anything else is a server we don't understand.
    public func connect() async throws {
        let response = try await nextResponse()
        guard case .untagged(.status(.ok, let code, _)) = response else {
            throw IMAPError(kind: .parseError, message: "unexpected greeting: \(response)")
        }
        if case .capability(let names) = code {
            capabilities = Set(names.map { $0.uppercased() })
        }
    }

    public func login(username: String, password: String) async throws {
        let result = try await run(
            IMAPCommandEncoder.login(tag: nextTag(), username: username, password: password))
        guard result.status == .ok else {
            throw IMAPError(kind: .commandFailed, message: "login failed", serverText: result.text)
        }
        if case .capability(let names) = result.code {
            capabilities = Set(names.map { $0.uppercased() })
        }
    }

    public func logout() async {
        _ = try? await run(IMAPCommandEncoder.simple(tag: nextTag(), "LOGOUT"))
        await transport.close()
    }

    // MARK: - Read path

    public func listMailboxes() async throws -> [Mailbox] {
        let result = try await run(IMAPCommandEncoder.simple(tag: nextTag(), "LIST \"\" \"*\""))
        try requireOK(result, "LIST")
        return result.untagged.compactMap {
            if case .list(let mailbox) = $0 { return mailbox }
            return nil
        }
    }

    public func examine(_ mailbox: String) async throws -> SelectedMailbox {
        try await open(mailbox, command: "EXAMINE")
    }

    /// Write-path variant (STORE/MOVE need a writable selection).
    public func select(_ mailbox: String) async throws -> SelectedMailbox {
        try await open(mailbox, command: "SELECT")
    }

    public func uidSearch(_ criteria: String) async throws -> [Int] {
        let sanitized = IMAPCommandEncoder.sanitizedCriteria(criteria)
        let result = try await run(IMAPCommandEncoder.simple(tag: nextTag(), "UID SEARCH \(sanitized)"))
        try requireOK(result, "SEARCH")
        return result.untagged.flatMap {
            if case .search(let uids) = $0 { return uids }
            return []
        }
    }

    public func fetchSummaries(uids: [Int]) async throws -> [MessageSummary] {
        guard !uids.isEmpty else { return [] }
        let set = uids.map(String.init).joined(separator: ",")
        // Delivered-To rides along for address attribution (it names the
        // actual delivery address); X-MailSentry-Mirrored is the mirror's
        // loop guard, checked before any body fetch.
        let result = try await run(
            IMAPCommandEncoder.simple(
                tag: nextTag(),
                "UID FETCH \(set) (UID FLAGS RFC822.SIZE INTERNALDATE ENVELOPE BODY.PEEK[HEADER.FIELDS (DELIVERED-TO X-MAILSENTRY-MIRRORED)])"))
        try requireOK(result, "FETCH")
        return result.fetchItems.compactMap { item in
            guard let uid = item.uid else { return nil }
            var deliveredTo: [String] = []
            var hasMirrorHeader = false
            if let fields = item.headerFields {
                deliveredTo = HeaderFieldsBlock.values(named: "Delivered-To", in: fields)
                hasMirrorHeader = !HeaderFieldsBlock.values(
                    named: "X-MailSentry-Mirrored", in: fields).isEmpty
            }
            return MessageSummary(
                uid: uid, flags: item.flags ?? [], size: item.size, envelope: item.envelope,
                internalDate: item.internalDate, deliveredTo: deliveredTo,
                hasMirrorHeader: hasMirrorHeader)
        }
    }

    /// Uploads one complete message. Used by the mirror; the read path never
    /// calls this. `internalDate` is validated-or-omitted by the encoder.
    public func append(mailbox: String, message: Data, internalDate: String? = nil) async throws
        -> AppendResult
    {
        let validated = internalDate.flatMap(IMAPCommandEncoder.validatedInternalDate)
        let result = try await run(
            IMAPCommandEncoder.append(
                tag: nextTag(), mailbox: mailbox, internalDate: validated, message: message))
        guard result.status == .ok else {
            throw IMAPError(kind: .commandFailed, message: "APPEND failed", serverText: result.text)
        }
        // UIDPLUS servers report [APPENDUID uidvalidity uid] in the tagged OK.
        if let open = result.text.range(of: "[APPENDUID "),
           let close = result.text.range(of: "]", range: open.upperBound..<result.text.endIndex) {
            let parts = result.text[open.upperBound..<close.lowerBound].split(separator: " ")
            if parts.count == 2, let validity = Int(parts[0]), let uid = Int(parts[1]) {
                return AppendResult(uidValidity: validity, uid: uid)
            }
        }
        return AppendResult()
    }

    public func fetchBody(uid: Int) async throws -> Data {
        // Size gate first: never pull a body the scanner would refuse anyway.
        let sizeResult = try await run(
            IMAPCommandEncoder.simple(tag: nextTag(), "UID FETCH \(uid) (UID RFC822.SIZE)"))
        try requireOK(sizeResult, "FETCH")
        guard let item = sizeResult.fetchItems.first(where: { $0.uid == uid }) else {
            throw IMAPError(kind: .notFound, message: "uid \(uid) not found")
        }
        if let size = item.size, size > configuration.maxBodyBytes {
            throw IMAPError(
                kind: .tooLarge,
                message: "message is \(size) bytes; cap is \(configuration.maxBodyBytes)")
        }

        let result = try await run(
            IMAPCommandEncoder.simple(tag: nextTag(), "UID FETCH \(uid) (BODY.PEEK[])"))
        try requireOK(result, "FETCH")
        guard let fetched = result.fetchItems.first(where: { $0.body != nil || $0.truncatedBody }),
              fetched.uid == nil || fetched.uid == uid
        else {
            throw IMAPError(kind: .notFound, message: "no body returned for uid \(uid)")
        }
        if fetched.truncatedBody {
            throw IMAPError(kind: .tooLarge, message: "server literal exceeded the transport cap")
        }
        return fetched.body ?? Data()
    }

    // MARK: - Write path (used by approved actions only)

    public func addFlags(uid: Int, flags: [String]) async throws {
        let list = flags.joined(separator: " ")
        let result = try await run(
            IMAPCommandEncoder.simple(tag: nextTag(), "UID STORE \(uid) +FLAGS.SILENT (\(list))"))
        try requireOK(result, "STORE")
    }

    public func move(uid: Int, to mailbox: String) async throws {
        if capabilities.isEmpty {
            try await refreshCapabilities()
        }
        let quoted = IMAPCommandEncoder.quotedMailbox(mailbox)
        if capabilities.contains("MOVE") {
            let result = try await run(
                IMAPCommandEncoder.simple(tag: nextTag(), "UID MOVE \(uid) \(quoted)"))
            try requireOK(result, "MOVE")
            return
        }
        // Fallback: COPY, flag \Deleted, expunge. UID EXPUNGE (UIDPLUS) only
        // touches our message; plain EXPUNGE purges every \Deleted message in
        // the mailbox — accepted when the server offers nothing better.
        let copy = try await run(
            IMAPCommandEncoder.simple(tag: nextTag(), "UID COPY \(uid) \(quoted)"))
        try requireOK(copy, "COPY")
        try await addFlags(uid: uid, flags: ["\\Deleted"])
        let expungeCommand = capabilities.contains("UIDPLUS") ? "UID EXPUNGE \(uid)" : "EXPUNGE"
        let expunge = try await run(IMAPCommandEncoder.simple(tag: nextTag(), expungeCommand))
        try requireOK(expunge, "EXPUNGE")
    }

    // MARK: - Command machinery

    private struct CommandResult {
        var status: IMAPCommandStatus
        var text: String
        var code: IMAPResponseCode?
        var untagged: [IMAPUntagged]

        var fetchItems: [IMAPFetchItem] {
            untagged.compactMap {
                if case .fetch(let item) = $0 { return item }
                return nil
            }
        }
    }

    private func open(_ mailbox: String, command: String) async throws -> SelectedMailbox {
        let quoted = IMAPCommandEncoder.quotedMailbox(mailbox)
        let result = try await run(IMAPCommandEncoder.simple(tag: nextTag(), "\(command) \(quoted)"))
        try requireOK(result, command)
        var state = SelectedMailbox(name: mailbox)
        for response in result.untagged {
            switch response {
            case .exists(let count):
                state.exists = count
            case .status(_, .uidValidity(let value), _):
                state.uidValidity = value
            case .status(_, .uidNext(let value), _):
                state.uidNext = value
            case .status(_, .some(.other(let inner)), _):
                let parts = inner.split(separator: " ")
                if parts.first?.uppercased() == "UIDVALIDITY", parts.count > 1 {
                    state.uidValidity = Int(parts[1])
                }
            default:
                break
            }
        }
        selected = state
        return state
    }

    private func refreshCapabilities() async throws {
        let result = try await run(IMAPCommandEncoder.simple(tag: nextTag(), "CAPABILITY"))
        try requireOK(result, "CAPABILITY")
        for case .capability(let names) in result.untagged {
            capabilities = Set(names.map { $0.uppercased() })
        }
    }

    private func requireOK(_ result: CommandResult, _ command: String) throws {
        guard result.status == .ok else {
            throw IMAPError(
                kind: .commandFailed, message: "\(command) failed", serverText: result.text)
        }
    }

    /// Sends the command's first chunk, then walks responses: continuations
    /// release the next chunk, untagged responses accumulate, and the tagged
    /// response for our tag ends the command. A stale tag is skipped rather
    /// than fatal — the stream stays usable after a timed-out predecessor.
    private func run(_ chunks: [Data]) async throws -> CommandResult {
        let deadline = Date().addingTimeInterval(configuration.commandTimeoutSeconds)
        guard let first = chunks.first else {
            throw IMAPError(kind: .parseError, message: "empty command")
        }
        let tag = String(decoding: first.prefix(while: { $0 != 0x20 }), as: UTF8.self)
        try await transport.send(first)
        var nextChunk = 1
        var untagged: [IMAPUntagged] = []
        // Backstop against a server that streams untagged responses forever
        // without ever answering the command.
        let maxUntagged = 10_000

        while true {
            guard untagged.count < maxUntagged else {
                throw IMAPError(kind: .parseError, message: "untagged response flood; giving up")
            }
            guard Date() < deadline else {
                throw IMAPError(
                    kind: .timeout,
                    message: "command timed out after \(configuration.commandTimeoutSeconds)s")
            }
            switch try await nextResponse() {
            case .continuation:
                if nextChunk < chunks.count {
                    try await transport.send(chunks[nextChunk])
                    nextChunk += 1
                }
            case .untagged(let response):
                untagged.append(response)
            case .tagged(let seenTag, let status, let text):
                guard seenTag == tag else { continue }
                var code: IMAPResponseCode?
                if let openBracket = text.range(of: "[CAPABILITY "),
                   let closeBracket = text.range(of: "]", range: openBracket.upperBound..<text.endIndex) {
                    let names = text[openBracket.upperBound..<closeBracket.lowerBound]
                        .split(separator: " ").map(String.init)
                    code = .capability(names)
                }
                return CommandResult(status: status, text: text, code: code, untagged: untagged)
            }
        }
    }

    private func nextResponse() async throws -> IMAPResponse {
        while pendingResponses.isEmpty {
            guard let chunk = try await transport.receive() else {
                throw IMAPError(kind: .connectionClosed, message: "connection closed by server")
            }
            do {
                pendingResponses.append(
                    contentsOf: try assembler.append(chunk).map(IMAPResponseParser.parse))
            } catch {
                throw IMAPError(kind: .parseError, message: "response line exceeded the size cap")
            }
        }
        return pendingResponses.removeFirst()
    }

    private func nextTag() -> String {
        tagNumber += 1
        return "a\(tagNumber)"
    }
}
