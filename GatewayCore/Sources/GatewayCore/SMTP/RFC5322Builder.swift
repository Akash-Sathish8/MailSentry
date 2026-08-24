import Foundation

/// Everything needed to construct one outgoing message. `fromAddress` is the
/// account identity — it is never agent-supplied.
public struct OutgoingMessage: Sendable, Equatable {
    public var fromDisplayName: String?
    public var fromAddress: String
    public var to: [String]
    public var subject: String
    public var bodyText: String
    public var inReplyTo: String?
    public var date: Date
    public var messageID: String

    public init(
        fromDisplayName: String? = nil, fromAddress: String, to: [String], subject: String,
        bodyText: String, inReplyTo: String? = nil, date: Date,
        messageID: String = "<\(UUID().uuidString.lowercased())@mailsentry.local>"
    ) {
        self.fromDisplayName = fromDisplayName
        self.fromAddress = fromAddress
        self.to = to
        self.subject = subject
        self.bodyText = bodyText
        self.inReplyTo = inReplyTo
        self.date = date
        self.messageID = messageID
    }
}

/// Builds RFC 5322 bytes from structured fields. GatepostCore deliberately
/// only *decodes*; the encoders live here, outside the analysis core.
///
/// Header injection is impossible by construction: every caller-supplied
/// value passes through control-character stripping, addresses are validated
/// against a narrow shape, and the body is quoted-printable encoded — there
/// is no path from agent input to a raw header line.
public enum RFC5322Builder {
    public enum BuildError: Error, Equatable {
        case invalidAddress(String)
        case noRecipients
    }

    public static func build(_ message: OutgoingMessage) throws -> Data {
        guard !message.to.isEmpty else { throw BuildError.noRecipients }
        let from = try validatedAddress(message.fromAddress)
        let recipients = try message.to.map(validatedAddress)

        var headers: [String] = []
        headers.append("Date: \(rfc5322Date(message.date))")
        headers.append("Message-ID: \(sanitize(message.messageID))")
        if let name = message.fromDisplayName, !name.isEmpty {
            headers.append("From: \(quotedDisplayName(name)) <\(from)>")
        } else {
            headers.append("From: \(from)")
        }
        headers.append("To: \(recipients.joined(separator: ", "))")
        headers.append("Subject: \(encodedSubject(message.subject))")
        if let inReplyTo = message.inReplyTo, !inReplyTo.isEmpty {
            let sanitized = sanitize(inReplyTo)
            headers.append("In-Reply-To: \(sanitized)")
            headers.append("References: \(sanitized)")
        }
        headers.append("MIME-Version: 1.0")
        headers.append("Content-Type: text/plain; charset=utf-8")
        headers.append("Content-Transfer-Encoding: quoted-printable")

        var out = Data(headers.joined(separator: "\r\n").utf8)
        out.append(contentsOf: Data("\r\n\r\n".utf8))
        out.append(quotedPrintable(message.bodyText))
        return out
    }

    /// Narrow, safe address shape: printable ASCII, exactly one `@`, no
    /// separators or quoting characters that could smuggle structure.
    public static func validatedAddress(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: "@", omittingEmptySubsequences: false)
        let forbidden = CharacterSet(charactersIn: "<>,;:\"()[]\\ \t\r\n")
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
              !parts[1].hasPrefix("."), !parts[1].hasSuffix("."),
              trimmed.unicodeScalars.allSatisfy({
                  $0.isASCII && $0.value > 0x20 && $0.value < 0x7F && !forbidden.contains($0)
              })
        else {
            throw BuildError.invalidAddress(trimmed)
        }
        return trimmed
    }

    /// Strips CR, LF, and other control characters — header values are data.
    static func sanitize(_ value: String) -> String {
        String(String.UnicodeScalarView(value.unicodeScalars.filter { $0.value >= 0x20 }))
    }

    static func quotedDisplayName(_ name: String) -> String {
        let cleaned = sanitize(name)
            .replacingOccurrences(of: "\\", with: "")
            .replacingOccurrences(of: "\"", with: "")
        return "\"\(cleaned)\""
    }

    /// ASCII subjects pass through sanitized; anything else becomes RFC 2047
    /// B-encoded words (UTF-8), chunked on scalar boundaries.
    static func encodedSubject(_ subject: String) -> String {
        let sanitized = sanitize(String(subject.prefix(500)))
        if sanitized.unicodeScalars.allSatisfy({ $0.isASCII }) {
            return sanitized
        }
        var words: [String] = []
        var chunk = ""
        for scalar in sanitized.unicodeScalars {
            if chunk.utf8.count + String(scalar).utf8.count > 45 {
                words.append(encodedWord(chunk))
                chunk = ""
            }
            chunk.unicodeScalars.append(scalar)
        }
        if !chunk.isEmpty { words.append(encodedWord(chunk)) }
        return words.joined(separator: " ")
    }

    private static func encodedWord(_ text: String) -> String {
        "=?UTF-8?B?\(Data(text.utf8).base64EncodedString())?="
    }

    /// Quoted-printable per RFC 2045: soft breaks at 75 columns, trailing
    /// space/tab on a line encoded, CRLF line endings.
    static func quotedPrintable(_ text: String) -> Data {
        var lines: [String] = []
        for sourceLine in text.replacingOccurrences(of: "\r\n", with: "\n").split(
            separator: "\n", omittingEmptySubsequences: false)
        {
            var encoded = ""
            let bytes = Array(String(sourceLine).utf8)
            for (index, byte) in bytes.enumerated() {
                let isLast = index == bytes.count - 1
                let literal: Bool
                switch byte {
                case 0x3D:  // '='
                    literal = false
                case 0x20, 0x09:  // space/tab: literal except at line end
                    literal = !isLast
                case 0x21...0x7E:
                    literal = true
                default:
                    literal = false
                }
                let piece = literal
                    ? String(UnicodeScalar(byte)) : String(format: "=%02X", byte)
                if encoded.count + piece.count > 75 {
                    lines.append(encoded + "=")  // soft break
                    encoded = ""
                }
                encoded.append(piece)
            }
            lines.append(encoded)
        }
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    static func rfc5322Date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter.string(from: date)
    }
}
