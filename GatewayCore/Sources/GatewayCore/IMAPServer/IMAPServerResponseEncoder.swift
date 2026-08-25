import Foundation
import GatepostCore

/// Serialization helpers for the server side: RFC 3501 quoting, ENVELOPE
/// construction from stored headers, and message-section extraction. The
/// messages being served are MirrorMessageBuilder output — headers already
/// unfolded-safe and control-stripped — so degradation paths (NIL fields)
/// exist for robustness, not as expected behavior.
enum IMAPServerResponseEncoder {
    static func quoted(_ value: String) -> String {
        var escaped = ""
        for scalar in value.unicodeScalars {
            if scalar == "\r" || scalar == "\n" {
                escaped.append(" ")
                continue
            }
            if scalar == "\"" || scalar == "\\" { escaped.append("\\") }
            escaped.unicodeScalars.append(scalar)
        }
        return "\"\(escaped)\""
    }

    static func nstring(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "NIL" }
        return quoted(value)
    }

    /// ENVELOPE per RFC 3501: (date subject from sender reply-to to cc bcc
    /// in-reply-to message-id). Sender and reply-to mirror From; Bcc is NIL
    /// always — the builder never preserves it.
    static func envelope(headers: [MIMEPart.Header]) -> String {
        func value(_ name: String) -> String? {
            headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        let from = addressList(value("From"))
        let fields = [
            nstring(value("Date")),
            nstring(value("Subject")),
            from, from, from,
            addressList(value("To")),
            addressList(value("Cc")),
            "NIL",
            nstring(value("In-Reply-To")),
            nstring(value("Message-ID")),
        ]
        return "(" + fields.joined(separator: " ") + ")"
    }

    /// `Ann <ann@example.com>, bob@example.com` → ((name adl mailbox host)…).
    /// Unparseable input degrades to NIL — clients treat that as absent,
    /// never as a wrong address.
    static func addressList(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "NIL" }
        var rendered: [String] = []
        for part in splitAddresses(raw) {
            guard let address = parseAddress(part) else { continue }
            rendered.append(
                "(\(nstring(address.name)) NIL \(nstring(address.mailbox)) \(nstring(address.host)))")
        }
        guard !rendered.isEmpty else { return "NIL" }
        return "(" + rendered.joined() + ")"
    }

    /// Splits an address-list header on commas that sit outside quoted
    /// strings and angle brackets.
    static func splitAddresses(_ raw: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        var inAngle = false
        for character in raw {
            switch character {
            case "\"": inQuotes.toggle()
            case "<" where !inQuotes: inAngle = true
            case ">" where !inQuotes: inAngle = false
            case "," where !inQuotes && !inAngle:
                parts.append(current)
                current = ""
                continue
            default: break
            }
            current.append(character)
        }
        parts.append(current)
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func parseAddress(_ part: String) -> IMAPAddress? {
        var name: String?
        var email = part
        if let open = part.lastIndex(of: "<"), let close = part.lastIndex(of: ">"),
           open < close {
            let display = part[..<open].trimmingCharacters(in: .whitespaces)
            if !display.isEmpty {
                name = display.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
            email = String(part[part.index(after: open)..<close])
        }
        guard let at = email.lastIndex(of: "@"), at != email.startIndex else { return nil }
        let mailbox = String(email[..<at])
        let host = String(email[email.index(after: at)...])
        guard !host.isEmpty else { return nil }
        return IMAPAddress(name: name, mailbox: mailbox, host: host)
    }

    // MARK: - Message sections

    private static func headerEndRange(_ message: Data) -> Range<Data.Index>? {
        message.range(of: Data("\r\n\r\n".utf8))
    }

    /// The header block including its terminating blank line, per the RFC's
    /// HEADER section semantics.
    static func headerBlock(_ message: Data) -> Data {
        guard let separator = headerEndRange(message) else { return message }
        return message.subdata(in: message.startIndex..<separator.upperBound)
    }

    static func textBlock(_ message: Data) -> Data {
        guard let separator = headerEndRange(message) else { return Data() }
        return message.subdata(in: separator.upperBound..<message.endIndex)
    }

    /// Matching header lines (with their folded continuations) plus the
    /// terminating blank line, byte-for-byte from the stored message.
    static func headerFields(_ message: Data, names: [String]) -> Data {
        let wanted = Set(names.map { $0.uppercased() })
        let block = String(decoding: headerBlock(message), as: UTF8.self)
        var kept: [String] = []
        var keepingCurrent = false
        for line in block.components(separatedBy: "\r\n") {
            if line.isEmpty { continue }
            if line.first == " " || line.first == "\t" {
                if keepingCurrent { kept.append(line) }
                continue
            }
            guard let colon = line.firstIndex(of: ":") else {
                keepingCurrent = false
                continue
            }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).uppercased()
            keepingCurrent = wanted.contains(name)
            if keepingCurrent { kept.append(line) }
        }
        let body = kept.isEmpty ? "" : kept.joined(separator: "\r\n") + "\r\n"
        return Data((body + "\r\n").utf8)
    }

    // MARK: - INTERNALDATE

    private static let internalDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "dd-MMM-yyyy HH:mm:ss +0000"
        return formatter
    }()

    /// The entry's validated source date when present, else the local arrival
    /// time — INTERNALDATE is required syntax once a client asks for it.
    static func internalDate(_ entry: LocalMailIndex.Entry) -> String {
        entry.internalDate ?? internalDateFormatter.string(from: entry.storedAt)
    }
}
