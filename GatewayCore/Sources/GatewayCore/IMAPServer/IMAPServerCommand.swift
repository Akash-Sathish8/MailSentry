import Foundation

/// One parsed client command line: tag, uppercased name (with the UID prefix
/// folded in, e.g. "UID FETCH"), and the remaining argument tokens. Literals
/// have already been assembled by `IMAPFrameAssembler`, so a LOGIN password
/// arrives here as a plain `.literal` token.
struct IMAPServerCommand {
    var tag: String
    var name: String
    var arguments: [IMAPToken]
}

enum IMAPServerCommandParser {
    enum Outcome {
        case command(IMAPServerCommand)
        /// `tag` is "*" when the line was too broken to carry one.
        case malformed(tag: String, message: String)
    }

    static func parse(_ raw: RawIMAPResponse) -> Outcome {
        var cursor = IMAPTokenCursor(IMAPTokenizer.tokenize(raw))
        guard case .atom(let tag)? = cursor.next(), !tag.isEmpty, tag != "*", tag != "+" else {
            return .malformed(tag: "*", message: "missing command tag")
        }
        guard case .atom(let word)? = cursor.next(), !word.isEmpty else {
            return .malformed(tag: tag, message: "missing command name")
        }
        var name = word.uppercased()
        if name == "UID" {
            guard case .atom(let sub)? = cursor.next() else {
                return .malformed(tag: tag, message: "UID needs a command")
            }
            name += " " + sub.uppercased()
        }
        var arguments: [IMAPToken] = []
        while let token = cursor.next() {
            arguments.append(token)
        }
        return .command(IMAPServerCommand(tag: tag, name: name, arguments: arguments))
    }
}

/// The FETCH data items this server understands. Everything else — partial
/// fetches, MIME sections, BODYSTRUCTURE — is refused with BAD so a client
/// never silently gets less than it asked for.
enum IMAPFetchRequestItem: Equatable {
    enum BodySection: Equatable {
        case full
        case header
        case text
        case headerFields([String])
    }

    case uid
    case flags
    case size
    case internalDate
    case envelope
    case body(section: BodySection, itemName: String)

    /// nil = unsupported item.
    static func parse(_ atom: String) -> IMAPFetchRequestItem? {
        let upper = atom.uppercased()
        switch upper {
        case "UID": return .uid
        case "FLAGS": return .flags
        case "RFC822.SIZE": return .size
        case "INTERNALDATE": return .internalDate
        case "ENVELOPE": return .envelope
        case "RFC822": return .body(section: .full, itemName: "RFC822")
        default: break
        }
        guard let open = upper.firstIndex(of: "["), upper.hasSuffix("]") else { return nil }
        let prefix = upper[..<open]
        guard prefix == "BODY" || prefix == "BODY.PEEK" else { return nil }
        // The response echoes BODY[section] — PEEK is a request-side nicety
        // (and moot here: the safe mailbox has no flags to avoid setting).
        let section = String(upper[upper.index(after: open)..<upper.index(before: upper.endIndex)])
        switch section {
        case "": return .body(section: .full, itemName: "BODY[]")
        case "HEADER": return .body(section: .header, itemName: "BODY[HEADER]")
        case "TEXT": return .body(section: .text, itemName: "BODY[TEXT]")
        default: break
        }
        guard section.hasPrefix("HEADER.FIELDS ("), section.hasSuffix(")") else { return nil }
        let names = section
            .dropFirst("HEADER.FIELDS (".count).dropLast()
            .split(separator: " ").map(String.init)
        guard !names.isEmpty else { return nil }
        return .body(
            section: .headerFields(names),
            itemName: "BODY[HEADER.FIELDS (\(names.joined(separator: " ")))]")
    }
}

/// RFC 3501 sequence sets (`2`, `4:7`, `1,3:*`), resolved lazily against the
/// existing values so `1:4294967295` never materializes anything.
struct IMAPSequenceSet {
    private var ranges: [ClosedRange<Int>]

    /// nil = malformed. `maxValue` substitutes `*`; 0 means an empty mailbox,
    /// which makes every `*` range empty.
    init?(_ raw: String, maxValue: Int) {
        var ranges: [ClosedRange<Int>] = []
        for element in raw.split(separator: ",") {
            let bounds = element.split(separator: ":", omittingEmptySubsequences: false)
            func resolve(_ part: Substring) -> Int? {
                if part == "*" { return maxValue }
                guard let value = Int(part), value > 0 else { return nil }
                return value
            }
            switch bounds.count {
            case 1:
                guard let value = resolve(bounds[0]) else { return nil }
                ranges.append(value...value)
            case 2:
                guard let low = resolve(bounds[0]), let high = resolve(bounds[1]) else { return nil }
                ranges.append(min(low, high)...max(low, high))
            default:
                return nil
            }
        }
        guard !ranges.isEmpty else { return nil }
        self.ranges = ranges
    }

    func contains(_ value: Int) -> Bool {
        guard value > 0 else { return false }
        return ranges.contains { $0.contains(value) }
    }
}
