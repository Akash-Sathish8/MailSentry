import Foundation

public enum IMAPCommandStatus: String, Sendable {
    case ok = "OK"
    case no = "NO"
    case bad = "BAD"
}

public enum IMAPResponseCode: Sendable, Equatable {
    case uidValidity(Int)
    case uidNext(Int)
    case capability([String])
    case other(String)
}

public struct IMAPFetchItem: Sendable, Equatable {
    public var sequenceNumber: Int
    public var uid: Int?
    public var flags: [String]?
    public var size: Int?
    public var envelope: IMAPEnvelope?
    public var body: Data?
    /// BODY[HEADER.FIELDS (...)] literal — parsed separately from `body` so a
    /// summary fetch carrying header fields can't be mistaken for a body.
    public var headerFields: Data?
    public var internalDate: String?
    public var truncatedBody: Bool = false
}

public enum IMAPUntagged: Sendable, Equatable {
    case status(IMAPCommandStatus, code: IMAPResponseCode?, text: String)
    case capability([String])
    case list(Mailbox)
    case exists(Int)
    case search([Int])
    case fetch(IMAPFetchItem)
    /// Recorded and skipped — unknown server chatter must never sink a command.
    case other(String)
}

public enum IMAPResponse: Sendable, Equatable {
    case continuation(String)
    case tagged(tag: String, status: IMAPCommandStatus, text: String)
    case untagged(IMAPUntagged)
}

/// Semantic layer: raw assembled responses in, structured responses out.
/// Same tolerance contract as the MIME parser — anything unrecognized becomes
/// `.untagged(.other)`, never a thrown error.
enum IMAPResponseParser {
    static func parse(_ raw: RawIMAPResponse) -> IMAPResponse {
        guard let first = raw.segments.first else { return .untagged(.other("")) }

        if first.hasPrefix("+") {
            return .continuation(String(first.dropFirst().trimmingCharacters(in: .whitespaces)))
        }
        if first.hasPrefix("* ") || first == "*" {
            return .untagged(parseUntagged(raw))
        }

        // Tagged: "<tag> <OK|NO|BAD> <human text>"
        let parts = first.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        if parts.count >= 2, let status = IMAPCommandStatus(rawValue: String(parts[1]).uppercased()) {
            return .tagged(
                tag: String(parts[0]), status: status,
                text: parts.count > 2 ? String(parts[2]) : "")
        }
        return .untagged(.other(raw.joinedText))
    }

    private static func parseUntagged(_ raw: RawIMAPResponse) -> IMAPUntagged {
        var cursor = IMAPTokenCursor(IMAPTokenizer.tokenize(raw))
        guard case .atom("*") = cursor.next() ?? .close else { return .other(raw.joinedText) }
        guard let second = cursor.next() else { return .other(raw.joinedText) }

        switch second {
        case .atom(let word):
            if let number = Int(word) {
                guard case .atom(let kind)? = cursor.next() else { return .other(raw.joinedText) }
                switch kind.uppercased() {
                case "EXISTS":
                    return .exists(number)
                case "FETCH":
                    return .fetch(parseFetch(sequenceNumber: number, cursor: &cursor, raw: raw))
                default:
                    return .other(raw.joinedText)
                }
            }
            switch word.uppercased() {
            case "OK", "NO", "BAD":
                let status = IMAPCommandStatus(rawValue: word.uppercased())!
                return parseStatus(status, raw: raw)
            case "CAPABILITY":
                var names: [String] = []
                while case .atom(let name)? = cursor.next() { names.append(name) }
                return .capability(names)
            case "LIST":
                return parseList(cursor: &cursor, raw: raw)
            case "SEARCH":
                var uids: [Int] = []
                while case .atom(let value)? = cursor.next() {
                    if let uid = Int(value) { uids.append(uid) }
                }
                return .search(uids)
            default:
                return .other(raw.joinedText)
            }
        default:
            return .other(raw.joinedText)
        }
    }

    /// `* OK [UIDVALIDITY 3857529045] UIDs valid` — the bracketed response
    /// code tokenizes as one atom; unwrap it here.
    private static func parseStatus(_ status: IMAPCommandStatus, raw: RawIMAPResponse) -> IMAPUntagged {
        let text = raw.joinedText
        guard let openBracket = text.range(of: "["),
              let closeBracket = text.range(of: "]", range: openBracket.upperBound..<text.endIndex)
        else {
            return .status(status, code: nil, text: text)
        }
        let inner = String(text[openBracket.upperBound..<closeBracket.lowerBound])
        let parts = inner.split(separator: " ").map(String.init)
        let code: IMAPResponseCode
        switch parts.first?.uppercased() {
        case "UIDVALIDITY" where parts.count > 1 && Int(parts[1]) != nil:
            code = .uidValidity(Int(parts[1])!)
        case "UIDNEXT" where parts.count > 1 && Int(parts[1]) != nil:
            code = .uidNext(Int(parts[1])!)
        case "CAPABILITY":
            code = .capability(Array(parts.dropFirst()))
        default:
            code = .other(inner)
        }
        return .status(status, code: code, text: text)
    }

    private static func parseList(cursor: inout IMAPTokenCursor, raw: RawIMAPResponse) -> IMAPUntagged {
        var attributes: [String] = []
        if cursor.peek() == .open {
            _ = cursor.next()
            while let token = cursor.next(), token != .close {
                if case .atom(let name) = token { attributes.append(name) }
            }
        }
        let delimiter = nstring(cursor.next())
        guard let name = nstring(cursor.next()) else { return .other(raw.joinedText) }
        return .list(Mailbox(name: name, attributes: attributes, delimiter: delimiter))
    }

    private static func parseFetch(
        sequenceNumber: Int, cursor: inout IMAPTokenCursor, raw: RawIMAPResponse
    ) -> IMAPFetchItem {
        var item = IMAPFetchItem(sequenceNumber: sequenceNumber)
        item.truncatedBody = raw.truncatedLiteral
        guard cursor.next() == .open else { return item }

        while let token = cursor.next(), token != .close {
            guard case .atom(let key) = token else { continue }
            switch key.uppercased() {
            case "UID":
                if case .atom(let value)? = cursor.next() { item.uid = Int(value) }
            case "FLAGS":
                if cursor.peek() == .open {
                    _ = cursor.next()
                    var flags: [String] = []
                    while let flagToken = cursor.next(), flagToken != .close {
                        if case .atom(let flag) = flagToken { flags.append(flag) }
                    }
                    item.flags = flags
                }
            case "RFC822.SIZE":
                if case .atom(let value)? = cursor.next() { item.size = Int(value) }
            case "INTERNALDATE":
                if case .quoted(let value)? = cursor.next() { item.internalDate = value }
            case "ENVELOPE":
                item.envelope = parseEnvelope(cursor: &cursor)
            // Order is load-bearing: the generic BODY[ case below would
            // swallow HEADER.FIELDS sections into `body`.
            case let fields where fields.uppercased().hasPrefix("BODY[HEADER.FIELDS"):
                switch cursor.next() {
                case .literal(let data): item.headerFields = data
                case .quoted(let text): item.headerFields = Data(text.utf8)
                default: break
                }
            case let body where body.uppercased().hasPrefix("BODY["):
                switch cursor.next() {
                case .literal(let data): item.body = data
                case .quoted(let text): item.body = Data(text.utf8)
                default: break
                }
            default:
                cursor.skipValue()
            }
        }
        return item
    }

    /// ENVELOPE: (date subject from sender reply-to to cc bcc in-reply-to
    /// message-id). Only the fields the gateway surfaces are kept; the rest
    /// are parsed for position and dropped.
    private static func parseEnvelope(cursor: inout IMAPTokenCursor) -> IMAPEnvelope? {
        guard cursor.next() == .open else { return nil }
        var envelope = IMAPEnvelope()
        envelope.date = nstring(cursor.next())
        envelope.subject = nstring(cursor.next())
        envelope.from = addressList(cursor: &cursor)
        _ = addressList(cursor: &cursor)  // sender
        _ = addressList(cursor: &cursor)  // reply-to
        envelope.to = addressList(cursor: &cursor)
        envelope.cc = addressList(cursor: &cursor)
        _ = addressList(cursor: &cursor)  // bcc — never used for attribution
        envelope.inReplyTo = nstring(cursor.next())
        envelope.messageID = nstring(cursor.next())
        // Tolerate servers appending extensions before the close.
        while let token = cursor.peek(), token != .close {
            cursor.skipValue()
        }
        _ = cursor.next()
        return envelope
    }

    private static func addressList(cursor: inout IMAPTokenCursor) -> [IMAPAddress] {
        guard cursor.peek() == .open else {
            _ = cursor.next()  // NIL (or malformed atom — consumed either way)
            return []
        }
        _ = cursor.next()
        var addresses: [IMAPAddress] = []
        while let token = cursor.peek(), token != .close {
            guard token == .open else {
                _ = cursor.next()
                continue
            }
            _ = cursor.next()
            let personal = nstring(cursor.next())
            _ = nstring(cursor.next())  // at-domain-list, obsolete
            let mailbox = nstring(cursor.next())
            let host = nstring(cursor.next())
            while let inner = cursor.peek(), inner != .close {
                _ = cursor.next()
            }
            _ = cursor.next()
            addresses.append(IMAPAddress(name: personal, mailbox: mailbox, host: host))
        }
        _ = cursor.next()
        return addresses
    }

    /// nstring: quoted, literal, or the NIL atom.
    private static func nstring(_ token: IMAPToken?) -> String? {
        switch token {
        case .quoted(let value):
            return value
        case .literal(let data):
            return String(decoding: data, as: UTF8.self)
        case .atom(let value):
            return value.uppercased() == "NIL" ? nil : value
        default:
            return nil
        }
    }
}

/// Reads header values out of a BODY[HEADER.FIELDS (...)] literal. Unfolds
/// continuations and collects every occurrence — Gmail emits multiple
/// Delivered-To lines on forwarded delivery paths.
enum HeaderFieldsBlock {
    static func values(named name: String, in data: Data) -> [String] {
        let unfolded = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n ", with: " ")
            .replacingOccurrences(of: "\n\t", with: " ")
        var result: [String] = []
        for line in unfolded.components(separatedBy: "\n") {
            guard let colon = line.firstIndex(of: ":"),
                  line[..<colon].trimmingCharacters(in: .whitespaces)
                      .caseInsensitiveCompare(name) == .orderedSame
            else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { result.append(value) }
        }
        return result
    }
}
