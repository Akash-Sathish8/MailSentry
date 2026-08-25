import Foundation
import GatepostCore

/// One connection's server-side IMAP state machine, serving the local safe
/// mailbox read-only over a `StreamTransport`. The command surface is the
/// minimum real clients need (python imaplib, node imapflow, curl): LOGIN,
/// mailbox discovery, EXAMINE/SELECT (both read-only), STATUS, FETCH/UID
/// FETCH of whole messages and header sections, UID SEARCH, LOGOUT. Every
/// mutating command answers NO — the safe mailbox cannot be changed over the
/// wire, by construction.
///
/// `verifyCredentials` is injected so tests never touch the keychain and the
/// daemon can re-read the stored password per attempt (rotation without a
/// restart). `run()` never throws out: protocol errors answer BAD/NO, stream
/// errors close the connection.
public actor IMAPServerSession {
    public struct Configuration: Sendable {
        public var maxLoginAttempts = 3
        /// Client literals exist for LOGIN arguments only; anything bigger is
        /// hostile and the connection is not worth resynchronizing.
        public var maxClientLiteralBytes = 64 * 1024

        public init() {}
    }

    private let transport: any StreamTransport
    private let store: LocalMailStore
    private let verifyCredentials: @Sendable (String, String) -> Bool
    private let configuration: Configuration

    private var assembler = IMAPFrameAssembler()
    private var authenticated = false
    /// Snapshot taken at SELECT/EXAMINE; stale-but-consistent is the
    /// cross-process contract with the mirror writer.
    private var selected: LocalMailIndex?
    private var failedLogins = 0

    public init(
        transport: any StreamTransport, store: LocalMailStore,
        verifyCredentials: @escaping @Sendable (String, String) -> Bool,
        configuration: Configuration = Configuration()
    ) {
        self.transport = transport
        self.store = store
        self.verifyCredentials = verifyCredentials
        self.configuration = configuration
    }

    public func run() async {
        await send("* OK [CAPABILITY IMAP4rev1] MailSentry safe mailbox ready\r\n")
        receive: while true {
            guard let chunk = ((try? await transport.receive()) ?? nil) else { break }
            let responses: [RawIMAPResponse]
            do {
                responses = try assembler.append(chunk)
            } catch {
                await send("* BAD command line too long\r\n")
                break
            }
            for raw in responses {
                if await handle(raw) { break receive }
            }
            if assembler.isAwaitingLiteral {
                guard assembler.pendingLiteralBytes <= configuration.maxClientLiteralBytes else {
                    await send("* BAD literal too large\r\n")
                    break
                }
                if assembler.awaitingContinuation {
                    await send("+ OK\r\n")
                }
            }
        }
        await transport.close()
    }

    // MARK: - Dispatch

    /// Returns true when the connection should close.
    private func handle(_ raw: RawIMAPResponse) async -> Bool {
        if raw.literals.contains(where: { $0.count > configuration.maxClientLiteralBytes })
            || raw.truncatedLiteral {
            await send("* BAD literal too large\r\n")
            return true
        }
        let command: IMAPServerCommand
        switch IMAPServerCommandParser.parse(raw) {
        case .malformed(let tag, let message):
            await send("\(tag) BAD \(message)\r\n")
            return false
        case .command(let parsed):
            command = parsed
        }

        switch command.name {
        case "CAPABILITY":
            await send("* CAPABILITY IMAP4rev1\r\n\(command.tag) OK CAPABILITY completed\r\n")
        case "NOOP":
            await send("\(command.tag) OK NOOP completed\r\n")
        case "LOGOUT":
            await send("* BYE MailSentry safe mailbox signing off\r\n\(command.tag) OK LOGOUT completed\r\n")
            return true
        case "LOGIN":
            return await login(command)
        case "LIST", "LSUB":
            guard requireAuth(command) != nil else { return await refuseUnauthenticated(command) }
            await list(command)
        case "SUBSCRIBE", "UNSUBSCRIBE":
            guard requireAuth(command) != nil else { return await refuseUnauthenticated(command) }
            await send("\(command.tag) OK \(command.name) completed\r\n")
        case "SELECT", "EXAMINE":
            guard requireAuth(command) != nil else { return await refuseUnauthenticated(command) }
            await select(command)
        case "STATUS":
            guard requireAuth(command) != nil else { return await refuseUnauthenticated(command) }
            await status(command)
        case "FETCH", "UID FETCH":
            guard requireAuth(command) != nil else { return await refuseUnauthenticated(command) }
            await fetch(command, byUID: command.name == "UID FETCH")
        case "SEARCH", "UID SEARCH":
            guard requireAuth(command) != nil else { return await refuseUnauthenticated(command) }
            await search(command, byUID: command.name == "UID SEARCH")
        case "APPEND", "STORE", "UID STORE", "EXPUNGE", "UID EXPUNGE", "COPY", "UID COPY",
             "MOVE", "UID MOVE", "CREATE", "DELETE", "RENAME":
            await send("\(command.tag) NO the safe mailbox is read-only\r\n")
        case "STARTTLS", "AUTHENTICATE", "IDLE", "CHECK", "CLOSE":
            await send("\(command.tag) NO \(command.name) not supported\r\n")
        default:
            await send("\(command.tag) BAD unsupported command\r\n")
        }
        return false
    }

    private func requireAuth(_ command: IMAPServerCommand) -> IMAPServerCommand? {
        authenticated ? command : nil
    }

    private func refuseUnauthenticated(_ command: IMAPServerCommand) async -> Bool {
        await send("\(command.tag) NO please LOGIN first\r\n")
        return false
    }

    // MARK: - Commands

    private func login(_ command: IMAPServerCommand) async -> Bool {
        guard !authenticated else {
            await send("\(command.tag) BAD already authenticated\r\n")
            return false
        }
        guard command.arguments.count == 2,
              let username = astring(command.arguments[0]),
              let password = astring(command.arguments[1]) else {
            await send("\(command.tag) BAD LOGIN needs a username and password\r\n")
            return false
        }
        guard verifyCredentials(username, password) else {
            failedLogins += 1
            if failedLogins >= configuration.maxLoginAttempts {
                await send("* BYE too many failed logins\r\n\(command.tag) NO LOGIN failed\r\n")
                return true
            }
            await send("\(command.tag) NO LOGIN failed\r\n")
            return false
        }
        authenticated = true
        await send("\(command.tag) OK [CAPABILITY IMAP4rev1] LOGIN completed\r\n")
        return false
    }

    private func list(_ command: IMAPServerCommand) async {
        // `LIST "" ""` asks for the hierarchy root (imaplib sends it).
        let pattern = command.arguments.count >= 2 ? astring(command.arguments[1]) : nil
        if let pattern, pattern.isEmpty {
            await send("* \(command.name) (\\Noselect) \"/\" \"\"\r\n")
        } else {
            await send("* \(command.name) (\\HasNoChildren) \"/\" INBOX\r\n")
        }
        await send("\(command.tag) OK \(command.name) completed\r\n")
    }

    private func select(_ command: IMAPServerCommand) async {
        guard let mailbox = command.arguments.first.flatMap(astring),
              mailbox.caseInsensitiveCompare("INBOX") == .orderedSame else {
            selected = nil
            await send("\(command.tag) NO no such mailbox\r\n")
            return
        }
        let index = store.loadIndex()
        selected = index
        await send(
            "* \(index.messages.count) EXISTS\r\n"
            + "* 0 RECENT\r\n"
            + "* FLAGS ()\r\n"
            + "* OK [PERMANENTFLAGS ()] read-only mailbox\r\n"
            + "* OK [UIDVALIDITY \(index.uidValidity)] UIDs valid\r\n"
            + "* OK [UIDNEXT \(index.uidNext)] predicted next UID\r\n"
            + "\(command.tag) OK [READ-ONLY] \(command.name) completed\r\n")
    }

    private func status(_ command: IMAPServerCommand) async {
        guard let mailbox = command.arguments.first.flatMap(astring),
              mailbox.caseInsensitiveCompare("INBOX") == .orderedSame else {
            await send("\(command.tag) NO no such mailbox\r\n")
            return
        }
        let index = store.loadIndex()
        var rendered: [String] = []
        for case .atom(let item) in command.arguments.dropFirst() {
            switch item.uppercased() {
            case "MESSAGES": rendered.append("MESSAGES \(index.messages.count)")
            case "UIDNEXT": rendered.append("UIDNEXT \(index.uidNext)")
            case "UIDVALIDITY": rendered.append("UIDVALIDITY \(index.uidValidity)")
            case "UNSEEN": rendered.append("UNSEEN 0")
            case "RECENT": rendered.append("RECENT 0")
            default:
                await send("\(command.tag) BAD unsupported STATUS item\r\n")
                return
            }
        }
        await send(
            "* STATUS INBOX (\(rendered.joined(separator: " ")))\r\n"
            + "\(command.tag) OK STATUS completed\r\n")
    }

    private func search(_ command: IMAPServerCommand, byUID: Bool) async {
        guard let snapshot = selected else {
            await send("\(command.tag) NO select INBOX first\r\n")
            return
        }
        let keys = command.arguments.compactMap(astring)
        guard keys.count == command.arguments.count, !keys.isEmpty else {
            await send("\(command.tag) BAD unsupported search key\r\n")
            return
        }
        var matched: [LocalMailIndex.Entry]
        switch keys[0].uppercased() {
        case "ALL" where keys.count == 1, "UNSEEN" where keys.count == 1:
            matched = snapshot.messages
        case "SEEN" where keys.count == 1:
            matched = []
        case "UID" where keys.count == 2:
            guard let set = IMAPSequenceSet(
                keys[1], maxValue: snapshot.messages.last?.uid ?? 0) else {
                await send("\(command.tag) BAD bad sequence set\r\n")
                return
            }
            matched = snapshot.messages.filter { set.contains($0.uid) }
        case "HEADER" where keys.count == 3 && keys[1].uppercased() == "MESSAGE-ID":
            // Clients search with or without the angle brackets.
            let bare = keys[2].trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
            matched = snapshot.messages.filter {
                $0.messageID == keys[2] || $0.messageID == "<\(bare)>"
            }
        default:
            await send("\(command.tag) BAD unsupported search key\r\n")
            return
        }
        let numbers = byUID
            ? matched.map(\.uid)
            : matched.compactMap { entry in
                snapshot.messages.firstIndex(of: entry).map { $0 + 1 }
            }
        let listing = numbers.isEmpty ? "" : " " + numbers.map(String.init).joined(separator: " ")
        await send(
            "* SEARCH\(listing)\r\n\(command.tag) OK \(command.name) completed\r\n")
    }

    private func fetch(_ command: IMAPServerCommand, byUID: Bool) async {
        guard let snapshot = selected else {
            await send("\(command.tag) NO select INBOX first\r\n")
            return
        }
        guard let first = command.arguments.first, case .atom(let setText) = first else {
            await send("\(command.tag) BAD FETCH needs a sequence set\r\n")
            return
        }
        let maxValue = byUID ? (snapshot.messages.last?.uid ?? 0) : snapshot.messages.count
        guard let set = IMAPSequenceSet(setText, maxValue: maxValue) else {
            await send("\(command.tag) BAD bad sequence set\r\n")
            return
        }

        var itemAtoms: [String] = []
        var rest = command.arguments.dropFirst()
        if rest.first == .open {
            rest = rest.dropFirst()
            while let token = rest.first, token != .close {
                guard case .atom(let atom) = token else {
                    await send("\(command.tag) BAD unsupported FETCH item\r\n")
                    return
                }
                itemAtoms.append(atom)
                rest = rest.dropFirst()
            }
        } else if case .atom(let atom)? = rest.first {
            itemAtoms.append(atom)
        }
        var items: [IMAPFetchRequestItem] = []
        for atom in itemAtoms {
            guard let item = IMAPFetchRequestItem.parse(atom) else {
                await send("\(command.tag) BAD unsupported FETCH item: \(atom)\r\n")
                return
            }
            items.append(item)
        }
        guard !items.isEmpty else {
            await send("\(command.tag) BAD FETCH needs data items\r\n")
            return
        }
        // A UID FETCH response always carries the UID (RFC 3501 6.4.8).
        if byUID, !items.contains(.uid) {
            items.insert(.uid, at: 0)
        }

        for (position, entry) in snapshot.messages.enumerated() {
            let matches = byUID ? set.contains(entry.uid) : set.contains(position + 1)
            guard matches else { continue }
            // Pruned since the snapshot: IMAP allows omitting the message.
            guard let payload = render(entry: entry, position: position + 1, items: items) else {
                continue
            }
            await sendData(payload)
        }
        await send("\(command.tag) OK \(command.name) completed\r\n")
    }

    private func render(
        entry: LocalMailIndex.Entry, position: Int, items: [IMAPFetchRequestItem]
    ) -> Data? {
        let needsMessage = items.contains {
            if case .body = $0 { return true }
            if case .envelope = $0 { return true }
            return false
        }
        var message: Data?
        if needsMessage {
            guard let data = store.messageData(uid: entry.uid) else { return nil }
            message = data
        }

        var response = Data("* \(position) FETCH (".utf8)
        var first = true
        for item in items {
            if !first { response.append(contentsOf: Data(" ".utf8)) }
            first = false
            switch item {
            case .uid:
                response.append(contentsOf: Data("UID \(entry.uid)".utf8))
            case .flags:
                response.append(contentsOf: Data("FLAGS ()".utf8))
            case .size:
                response.append(contentsOf: Data("RFC822.SIZE \(entry.size)".utf8))
            case .internalDate:
                let date = IMAPServerResponseEncoder.internalDate(entry)
                response.append(contentsOf: Data("INTERNALDATE \"\(date)\"".utf8))
            case .envelope:
                let headers = MIMEParser().parse(message ?? Data()).root.headers
                let envelope = IMAPServerResponseEncoder.envelope(headers: headers)
                response.append(contentsOf: Data("ENVELOPE \(envelope)".utf8))
            case .body(let section, let itemName):
                let payload: Data
                switch section {
                case .full:
                    payload = message ?? Data()
                case .header:
                    payload = IMAPServerResponseEncoder.headerBlock(message ?? Data())
                case .text:
                    payload = IMAPServerResponseEncoder.textBlock(message ?? Data())
                case .headerFields(let names):
                    payload = IMAPServerResponseEncoder.headerFields(
                        message ?? Data(), names: names)
                }
                response.append(contentsOf: Data("\(itemName) {\(payload.count)}\r\n".utf8))
                response.append(payload)
            }
        }
        response.append(contentsOf: Data(")\r\n".utf8))
        return response
    }

    // MARK: - Argument and transport helpers

    private func astring(_ token: IMAPToken) -> String? {
        switch token {
        case .atom(let value): return value
        case .quoted(let value): return value
        case .literal(let data): return String(decoding: data, as: UTF8.self)
        case .open, .close: return nil
        }
    }

    private func send(_ text: String) async {
        await sendData(Data(text.utf8))
    }

    private func sendData(_ data: Data) async {
        try? await transport.send(data)
    }
}
