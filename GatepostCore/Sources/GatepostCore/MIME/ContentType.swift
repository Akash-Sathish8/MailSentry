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
    public static func parse(_ raw: String) -> ContentType? {
        let segments = raw.split(separator: ";", omittingEmptySubsequences: false)
        guard let mediaSegment = segments.first else { return nil }

        let media = mediaSegment.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let mediaParts = media.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard mediaParts.count == 2,
              !mediaParts[0].isEmpty,
              !mediaParts[1].isEmpty else { return nil }

        var parameters: [String: String] = [:]
        for segment in segments.dropFirst() {
            let pair = segment.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { continue }
            let key = pair[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var value = pair[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            guard !key.isEmpty else { continue }
            parameters[key] = value
        }

        return ContentType(
            type: String(mediaParts[0]),
            subtype: String(mediaParts[1]),
            parameters: parameters,
            raw: raw
        )
    }
}
