import Foundation

/// Builds outgoing command transmissions. A command is a sequence of chunks;
/// every chunk after the first is sent only once the server answers `+`
/// (a literal continuation). Credentials always go as literals — no quoting
/// rules to get wrong, no characters to escape.
enum IMAPCommandEncoder {
    static func simple(tag: String, _ command: String) -> [Data] {
        [Data("\(tag) \(command)\r\n".utf8)]
    }

    static func login(tag: String, username: String, password: String) -> [Data] {
        [
            Data("\(tag) LOGIN {\(username.utf8.count)}\r\n".utf8),
            Data("\(username) {\(password.utf8.count)}\r\n".utf8),
            Data("\(password)\r\n".utf8),
        ]
    }

    /// Mailbox names go as quoted strings with `\` and `"` escaped. Control
    /// characters are stripped outright — a mailbox name is data, never an
    /// opportunity to inject a second command line. (Non-ASCII names would
    /// need IMAP UTF-7 or literals; out of scope until a real server demands
    /// it, and stripping keeps the failure shape safe.)
    static func quotedMailbox(_ name: String) -> String {
        var escaped = ""
        for character in name.unicodeScalars {
            if character == "\r" || character == "\n" || character.value < 0x20 { continue }
            if character == "\"" || character == "\\" { escaped.append("\\") }
            escaped.unicodeScalars.append(character)
        }
        return "\"\(escaped)\""
    }

    /// Search criteria are constrained to one line for the same reason.
    static func sanitizedCriteria(_ criteria: String) -> String {
        criteria.components(separatedBy: .newlines).joined(separator: " ")
    }
}
