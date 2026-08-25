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

    /// Search criteria are constrained to one printable-ASCII line: control
    /// characters and 8-bit text would need literal syntax this client never
    /// emits inside SEARCH (strict servers answer BAD to raw 8-bit), and a
    /// trailing `{N}` marker would leave the server waiting for literal bytes
    /// that never come — desyncing the session — so that shape is removed.
    static func sanitizedCriteria(_ criteria: String) -> String {
        var cleaned = String(String.UnicodeScalarView(
            criteria.components(separatedBy: .newlines).joined(separator: " ")
                .unicodeScalars.filter { $0.value >= 0x20 && $0.value < 0x7F }))
        while let marker = cleaned.range(of: #"\{\d+\+?\}\s*$"#, options: .regularExpression) {
            cleaned.removeSubrange(marker)
        }
        return cleaned
    }

    /// APPEND rides the same continuation machinery as LOGIN: chunk 1 ends
    /// with the literal marker, chunk 2 (the message + CRLF) is released only
    /// after the server's `+`. No flags argument on purpose — mirrored copies
    /// must arrive unread.
    static func append(tag: String, mailbox: String, internalDate: String?, message: Data)
        -> [Data]
    {
        var command = "\(tag) APPEND \(quotedMailbox(mailbox))"
        if let internalDate {
            command += " \"\(internalDate)\""
        }
        command += " {\(message.count)}\r\n"
        var literal = message
        literal.append(contentsOf: Data("\r\n".utf8))
        return [Data(command.utf8), literal]
    }

    /// INTERNALDATE comes from the source server — server data that would be
    /// interpolated back into a command line. Validate against the strict
    /// RFC 3501 date-time shape or drop it (the destination stamps now).
    static func validatedInternalDate(_ raw: String) -> String? {
        let pattern = #"^[ 0-3]?\d-(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)-\d{4} \d{2}:\d{2}:\d{2} [+-]\d{4}$"#
        guard raw.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return raw
    }
}
