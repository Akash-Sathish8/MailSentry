import Foundation

/// Decodes bytes according to a declared charset label, with the spec's
/// fallback behavior: unsupported or lying charset declarations never fail —
/// they fall back to lossy UTF-8 (invalid sequences become U+FFFD) and a
/// warning diagnostic is recorded so the failure is visible in evidence.
///
/// Supported per spec: UTF-8, ISO-8859-1, US-ASCII, Windows-1252. Shared by
/// RFC 2047 header decoding (Task 2) and body decoding (Task 3).
enum Charset {
    static func decode(_ data: Data, declaredLabel: String) -> (text: String, diagnostic: ParseDiagnostic?) {
        let encoding: String.Encoding?
        switch declaredLabel.trimmingCharacters(in: .whitespaces).lowercased() {
        case "utf-8", "utf8":
            encoding = .utf8
        case "us-ascii", "ascii":
            encoding = .ascii
        case "iso-8859-1", "iso8859-1", "latin1":
            encoding = .isoLatin1
        case "windows-1252", "cp1252", "cp-1252":
            encoding = .windowsCP1252
        default:
            encoding = nil
        }

        guard let encoding else {
            return (
                String(decoding: data, as: UTF8.self),
                ParseDiagnostic(
                    severity: .warning,
                    code: "unknown-charset",
                    detail: "Charset \"\(declaredLabel)\" is not supported; decoded as lossy UTF-8."
                )
            )
        }

        if let text = String(data: data, encoding: encoding) {
            return (text, nil)
        }

        // Declared charset didn't match the bytes (e.g. high bytes in us-ascii).
        return (
            String(decoding: data, as: UTF8.self),
            ParseDiagnostic(
                severity: .warning,
                code: "charset-decode-failed",
                detail: "Bytes did not decode as declared charset \"\(declaredLabel)\"; decoded as lossy UTF-8."
            )
        )
    }
}
