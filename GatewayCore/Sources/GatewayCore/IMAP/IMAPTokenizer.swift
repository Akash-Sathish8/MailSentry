import Foundation

enum IMAPToken: Equatable, Sendable {
    case atom(String)
    case quoted(String)
    case literal(Data)
    case open
    case close
}

/// Flat tokenizer over an assembled response: parens, quoted strings with
/// backslash escapes, literals (already extracted by the assembler), and
/// atoms. Bracketed forms (`BODY[]`, `[UIDVALIDITY 3857529045]`) stay one
/// atom — bracket content may contain spaces and parens that are not
/// structure at this level. Tolerant: unterminated quotes/brackets take the
/// rest of the segment rather than failing.
enum IMAPTokenizer {
    static func tokenize(_ raw: RawIMAPResponse) -> [IMAPToken] {
        var tokens: [IMAPToken] = []
        for (index, segment) in raw.segments.enumerated() {
            tokens.append(contentsOf: tokenizeText(segment))
            if index < raw.literals.count {
                tokens.append(.literal(raw.literals[index]))
            }
        }
        return tokens
    }

    static func tokenizeText(_ text: String) -> [IMAPToken] {
        var tokens: [IMAPToken] = []
        let characters = Array(text)
        var index = 0

        while index < characters.count {
            let character = characters[index]
            switch character {
            case " ", "\t":
                index += 1
            case "(":
                tokens.append(.open)
                index += 1
            case ")":
                tokens.append(.close)
                index += 1
            case "\"":
                index += 1
                var value = ""
                while index < characters.count, characters[index] != "\"" {
                    if characters[index] == "\\", index + 1 < characters.count {
                        index += 1
                    }
                    value.append(characters[index])
                    index += 1
                }
                index += 1  // past closing quote (or end, if unterminated)
                tokens.append(.quoted(value))
            default:
                var value = ""
                var bracketDepth = 0
                while index < characters.count {
                    let c = characters[index]
                    if bracketDepth == 0, c == " " || c == "(" || c == ")" || c == "\"" {
                        break
                    }
                    if c == "[" { bracketDepth += 1 }
                    if c == "]" { bracketDepth = max(0, bracketDepth - 1) }
                    value.append(c)
                    index += 1
                }
                tokens.append(.atom(value))
            }
        }
        return tokens
    }
}

/// Forward-only cursor used by the semantic parsers.
struct IMAPTokenCursor {
    private let tokens: [IMAPToken]
    private var index = 0

    init(_ tokens: [IMAPToken]) {
        self.tokens = tokens
    }

    var isAtEnd: Bool { index >= tokens.count }

    func peek() -> IMAPToken? {
        index < tokens.count ? tokens[index] : nil
    }

    mutating func next() -> IMAPToken? {
        guard index < tokens.count else { return nil }
        defer { index += 1 }
        return tokens[index]
    }

    /// Consumes one value: an atom/quoted/literal, or a balanced paren group.
    /// This is how unknown FETCH attributes are skipped without understanding.
    mutating func skipValue() {
        guard let token = next() else { return }
        guard token == .open else { return }
        var depth = 1
        while depth > 0, let token = next() {
            if token == .open { depth += 1 }
            if token == .close { depth -= 1 }
        }
    }
}
