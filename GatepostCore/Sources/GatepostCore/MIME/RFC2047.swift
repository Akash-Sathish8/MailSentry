import Foundation

/// RFC 2047 encoded-word decoding for header values:
/// `=?charset?B|Q?encoded-text?=`.
///
/// Tolerant by design: a word that fails to decode is left in place verbatim
/// (with a diagnostic) rather than dropped, so nothing an attacker sends can
/// vanish from evidence. Whitespace between two adjacent *valid* encoded words
/// is elided per RFC 2047 §6.2 — that is how multi-line encoded subjects
/// reassemble after unfolding.
public enum RFC2047 {
    public struct Decoded: Sendable {
        public var text: String
        public var diagnostics: [ParseDiagnostic]
    }

    // charset and encoded-text may not contain '?' or space; encoding is a
    // single B/Q letter. Charset may carry an RFC 2231 language suffix
    // ("utf-8*en"), stripped before lookup.
    private static let pattern = "=\\?([^? ]+)\\?([bBqQ])\\?([^? ]*)\\?="

    public static func decode(_ raw: String) -> Decoded {
        guard raw.contains("=?"),
              let regex = try? NSRegularExpression(pattern: pattern) else {
            return Decoded(text: raw, diagnostics: [])
        }

        let ns = raw as NSString
        let matches = regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return Decoded(text: raw, diagnostics: []) }

        var out = ""
        var diagnostics: [ParseDiagnostic] = []
        var lastEnd = 0
        var previousWasEncoded = false

        for match in matches {
            let gap = ns.substring(with: NSRange(location: lastEnd, length: match.range.location - lastEnd))
            let charsetLabel = ns.substring(with: match.range(at: 1))
            let encoding = ns.substring(with: match.range(at: 2))
            let payload = ns.substring(with: match.range(at: 3))

            if let (word, wordDiagnostics) = decodeWord(
                charsetLabel: charsetLabel,
                encoding: encoding,
                payload: payload
            ) {
                let gapIsFoldingSpace = previousWasEncoded
                    && !gap.isEmpty
                    && gap.allSatisfy { $0 == " " || $0 == "\t" }
                if !gapIsFoldingSpace { out += gap }
                out += word
                diagnostics += wordDiagnostics
                previousWasEncoded = true
            } else {
                out += gap
                out += ns.substring(with: match.range)
                diagnostics.append(
                    ParseDiagnostic(
                        severity: .warning,
                        code: "malformed-encoded-word",
                        detail: "Encoded word failed to decode and was left verbatim."
                    )
                )
                previousWasEncoded = false
            }
            lastEnd = match.range.location + match.range.length
        }

        out += ns.substring(from: lastEnd)
        return Decoded(text: out, diagnostics: diagnostics)
    }

    /// Returns nil when the payload is not decodable under the stated encoding;
    /// the caller then keeps the raw word.
    private static func decodeWord(
        charsetLabel: String,
        encoding: String,
        payload: String
    ) -> (String, [ParseDiagnostic])? {
        let bytes: Data?
        switch encoding.lowercased() {
        case "b":
            var padded = payload
            let remainder = padded.count % 4
            if remainder != 0 { padded += String(repeating: "=", count: 4 - remainder) }
            bytes = Data(base64Encoded: padded)
        case "q":
            bytes = decodeQ(payload)
        default:
            bytes = nil
        }
        guard let data = bytes else { return nil }

        let label = charsetLabel.split(separator: "*").first.map(String.init) ?? charsetLabel
        let (text, diagnostic) = Charset.decode(data, declaredLabel: label)
        return (text, diagnostic.map { [$0] } ?? [])
    }

    /// Q encoding (RFC 2047 §4.2): like quoted-printable, plus underscore
    /// means space. Lowercase hex is tolerated.
    private static func decodeQ(_ payload: String) -> Data? {
        var out = Data()
        let bytes = Array(payload.utf8)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == UInt8(ascii: "_") {
                out.append(0x20)
                i += 1
            } else if b == UInt8(ascii: "=") {
                guard i + 2 < bytes.count,
                      let hi = hexValue(bytes[i + 1]),
                      let lo = hexValue(bytes[i + 2]) else { return nil }
                out.append(hi << 4 | lo)
                i += 3
            } else {
                out.append(b)
                i += 1
            }
        }
        return out
    }

    private static func hexValue(_ b: UInt8) -> UInt8? {
        switch b {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return b - UInt8(ascii: "0")
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return b - UInt8(ascii: "A") + 10
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return b - UInt8(ascii: "a") + 10
        default: return nil
        }
    }
}
