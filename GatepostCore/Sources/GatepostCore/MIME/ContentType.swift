import Foundation

/// A parsed `Content-Type` header value.
///
/// Parsing here is deliberately narrow: a `type/subtype` split plus simple
/// `;`-delimited parameters. RFC 2231 parameter continuations are out of scope
/// for v1 and are treated as opaque (the raw parameter is ignored, not
/// reconstructed). Fuller quoted-string handling arrives with the header work.
public struct ContentType: Equatable, Sendable {
    /// Lowercased top-level type, e.g. `"text"`, `"multipart"`.
    public var type: String
    /// Lowercased subtype, e.g. `"plain"`, `"alternative"`.
    public var subtype: String
    /// Parameters with lowercased keys; values preserved as written.
    public var parameters: [String: String]
    /// The original, unparsed header value (for evidence display).
    public var raw: String

    public init(type: String, subtype: String, parameters: [String: String], raw: String) {
        self.type = type
        self.subtype = subtype
        self.parameters = parameters
        self.raw = raw
    }

    public var mediaType: String { "\(type)/\(subtype)" }
    public var charset: String? { parameters["charset"] }
    public var boundary: String? { parameters["boundary"] }

    public var isMultipart: Bool { type == "multipart" }
    public var isText: Bool { type == "text" }

    /// Parses a raw `Content-Type` value. Returns `nil` only when the value has
    /// no usable `type/subtype`; callers then fall back to the MIME default of
    /// `text/plain`.
    ///
    /// Parameter splitting is quoted-string aware: `boundary="a;b"` survives
    /// intact, and `\"` quoted-pairs inside values resolve. RFC 2231 continued
    /// parameters (`name*0=`) stay as opaque literal keys per spec.
    public static func parse(_ raw: String) -> ContentType? {
        let segments = splitParameters(raw)
        guard let mediaSegment = segments.first else { return nil }

        let media = mediaSegment.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // A media type carries no internal whitespace. A stray space (a malformed
        // header that used a space instead of ';' before its parameters, e.g.
        // "text/html charset=utf-8") separates the real type from junk that
        // tolerant clients still render — keep only the leading token so the
        // subtype does not swallow "html charset=utf-8" and dodge detectors.
        let mediaToken = media.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? media
        let mediaParts = mediaToken.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard mediaParts.count == 2,
              !mediaParts[0].isEmpty,
              !mediaParts[1].isEmpty else { return nil }

        var parameters: [String: String] = [:]
        for segment in segments.dropFirst() {
            guard let eq = segment.firstIndex(of: "=") else { continue }
            let key = segment[..<eq]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard !key.isEmpty else { continue }
            let value = String(segment[segment.index(after: eq)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            parameters[key] = unquote(value)
        }

        return ContentType(
            type: String(mediaParts[0]),
            subtype: String(mediaParts[1]),
            parameters: parameters,
            raw: raw
        )
    }

    /// Splits on `;` only outside double quotes; `\` escapes inside quotes.
    private static func splitParameters(_ raw: String) -> [String] {
        var segments: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        for ch in raw {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            switch ch {
            case "\\" where inQuotes:
                current.append(ch)
                escaped = true
            case "\"":
                inQuotes.toggle()
                current.append(ch)
            case ";" where !inQuotes:
                segments.append(current)
                current = ""
            default:
                current.append(ch)
            }
        }
        segments.append(current)
        return segments
    }

    /// Strips surrounding quotes and resolves `\X` quoted-pairs. An
    /// unterminated quote is tolerated: the rest of the value counts as quoted.
    private static func unquote(_ value: String) -> String {
        guard value.hasPrefix("\"") else { return value }
        var out = ""
        var escaped = false
        for ch in value.dropFirst() {
            if escaped {
                out.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if ch == "\"" { break }
            out.append(ch)
        }
        return out
    }
}
