import Foundation

/// Content-Transfer-Encoding decoding for message bodies (RFC 2045 §6).
///
/// Both decoders are hand-rolled because tolerance is the point: Foundation's
/// base64 is all-or-nothing about padding and alphabet, and an attacker must
/// not be able to hide a payload behind a technically-invalid byte. Decoding
/// never fails — bad input degrades to best-effort output plus diagnostics,
/// and output is capped at `limit` so a huge body cannot exhaust memory
/// (scanning a truncated prefix beats scanning nothing).
enum TransferEncoding {
    static func decode(
        _ body: Data,
        encoding: String?,
        limit: Int = MIMEParser.Limits.maxDecodedPartBytes
    ) -> (data: Data, diagnostics: [ParseDiagnostic]) {
        let label = (encoding ?? "7bit").trimmingCharacters(in: .whitespaces).lowercased()
        switch label {
        case "", "7bit", "8bit", "binary":
            return identity(body, limit: limit)
        case "base64":
            return decodeBase64(body, limit: limit)
        case "quoted-printable":
            return decodeQuotedPrintable(body, limit: limit)
        default:
            // Pass unknown encodings through: if the body is actually text the
            // detectors still see it; if binary, charset fallback yields noise
            // no detector matches.
            var (data, diagnostics) = identity(body, limit: limit)
            diagnostics.append(
                ParseDiagnostic(
                    severity: .warning,
                    code: "unknown-transfer-encoding",
                    detail: "Content-Transfer-Encoding \"\(label)\" is not supported; bytes passed through."
                )
            )
            return (data, diagnostics)
        }
    }

    private static func identity(_ body: Data, limit: Int) -> (Data, [ParseDiagnostic]) {
        guard body.count > limit else { return (body, []) }
        return (body.prefix(limit), [tooLarge(body.count)])
    }

    private static func tooLarge(_ actual: Int) -> ParseDiagnostic {
        ParseDiagnostic(
            severity: .warning,
            code: "decoded-part-too-large",
            detail: "Decoded part exceeds \(MIMEParser.Limits.maxDecodedPartBytes) bytes (\(actual)); truncated."
        )
    }

    // MARK: - base64

    private static let base64Values: [Int8] = {
        var table = [Int8](repeating: -1, count: 256)
        for (i, c) in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8.enumerated() {
            table[Int(c)] = Int8(i)
        }
        return table
    }()

    /// Continuous 6-bit accumulation: a final unpadded 2- or 3-char quantum
    /// flushes its complete bytes naturally, and leftover bits (an impossible
    /// partial byte) are dropped, matching what strict decoders reject.
    static func decodeBase64(_ body: Data, limit: Int) -> (Data, [ParseDiagnostic]) {
        var out = Data()
        out.reserveCapacity(min(body.count * 3 / 4 + 3, limit))
        var acc = 0
        var bits = 0
        var sawAlien = false
        var truncated = false

        loop: for byte in body {
            switch byte {
            case 0x0A, 0x0D, 0x20, 0x09:
                continue // line wrapping / whitespace is expected in mail bodies
            case UInt8(ascii: "="):
                break loop // padding: end of data
            default:
                let value = base64Values[Int(byte)]
                if value < 0 {
                    sawAlien = true
                    continue
                }
                acc = (acc << 6) | Int(value)
                bits += 6
                if bits >= 8 {
                    bits -= 8
                    out.append(UInt8((acc >> bits) & 0xFF))
                    if out.count >= limit {
                        truncated = true
                        break loop
                    }
                }
            }
        }

        var diagnostics: [ParseDiagnostic] = []
        if sawAlien {
            diagnostics.append(
                ParseDiagnostic(
                    severity: .warning,
                    code: "invalid-base64-body",
                    detail: "Body contained bytes outside the base64 alphabet; they were skipped."
                )
            )
        }
        if truncated { diagnostics.append(tooLarge(body.count)) }
        return (out, diagnostics)
    }

    // MARK: - quoted-printable

    /// Body QP per RFC 2045 §6.7. Deliberately NOT shared with `RFC2047.decodeQ`:
    /// header Q-encoding treats underscore as space, body QP does not.
    static func decodeQuotedPrintable(_ body: Data, limit: Int) -> (Data, [ParseDiagnostic]) {
        let bytes = [UInt8](body)
        var out = Data()
        out.reserveCapacity(min(bytes.count, limit))
        var i = 0
        var sawInvalid = false
        var truncated = false
        // Literal (not =XX-encoded) SP/HT run at the output tail. Only literal
        // trailing whitespace is transport padding to strip at a hard break —
        // an intentional trailing space arrives as =20 and must survive.
        var literalTrailingWSP = 0

        while i < bytes.count {
            if out.count >= limit {
                truncated = true
                break
            }
            let b = bytes[i]

            if b == UInt8(ascii: "=") {
                if i + 1 < bytes.count, bytes[i + 1] == 0x0A {
                    i += 2 // =LF soft break
                    continue
                }
                if i + 2 < bytes.count, bytes[i + 1] == 0x0D, bytes[i + 2] == 0x0A {
                    i += 3 // =CRLF soft break
                    continue
                }
                if i + 2 < bytes.count,
                   let hi = hexValue(bytes[i + 1]),
                   let lo = hexValue(bytes[i + 2]) {
                    out.append(hi << 4 | lo)
                    literalTrailingWSP = 0
                    i += 3
                    continue
                }
                // Invalid escape: emit the '=' verbatim so nothing an attacker
                // sent can vanish; following bytes flow through normally.
                sawInvalid = true
                out.append(b)
                literalTrailingWSP = 0
                i += 1
                continue
            }

            if b == 0x0D || b == 0x0A {
                if literalTrailingWSP > 0 {
                    out.removeLast(literalTrailingWSP)
                    literalTrailingWSP = 0
                }
                out.append(b)
                i += 1
                continue
            }

            literalTrailingWSP = (b == 0x20 || b == 0x09) ? literalTrailingWSP + 1 : 0
            out.append(b)
            i += 1
        }

        var diagnostics: [ParseDiagnostic] = []
        if sawInvalid {
            diagnostics.append(
                ParseDiagnostic(
                    severity: .warning,
                    code: "invalid-quoted-printable",
                    detail: "Body contained invalid quoted-printable escapes; they were kept verbatim."
                )
            )
        }
        if truncated { diagnostics.append(tooLarge(bytes.count)) }
        return (out, diagnostics)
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
