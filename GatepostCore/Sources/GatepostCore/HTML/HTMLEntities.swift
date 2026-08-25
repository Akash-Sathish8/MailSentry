import Foundation

/// Minimal entity decoding, used only to judge what hidden text *means*
/// (padding vs. substance). Source text shown in evidence keeps its entities
/// as written — the raw form is the honest evidence.
enum HTMLEntities {
    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": "\u{00A0}", "zwnj": "\u{200C}", "zwj": "\u{200D}",
        "shy": "\u{00AD}", "ensp": "\u{2002}", "emsp": "\u{2003}",
        "thinsp": "\u{2009}",
    ]

    private static func resolve(body: some StringProtocol) -> String? {
        if body.hasPrefix("#x") || body.hasPrefix("#X") {
            if let value = UInt32(body.dropFirst(2), radix: 16), let scalar = Unicode.Scalar(value) {
                return String(scalar)
            }
            return nil
        }
        if body.hasPrefix("#") {
            if let value = UInt32(body.dropFirst()), let scalar = Unicode.Scalar(value) {
                return String(scalar)
            }
            return nil
        }
        return named[String(body)]
    }

    static func decode(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var out = ""
        var rest = Substring(input)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            rest = rest[amp...]
            guard let semi = rest.firstIndex(of: ";"),
                  rest.distance(from: rest.startIndex, to: semi) <= 12 else {
                out.append(rest.removeFirst()) // lone '&'
                continue
            }
            let body = rest[rest.index(after: rest.startIndex)..<semi]
            if let replacement = resolve(body: body) {
                out += replacement
                rest = rest[rest.index(after: semi)...]
            } else {
                out.append(rest.removeFirst()) // unknown entity: keep verbatim
            }
        }
        out += rest
        return out
    }

    /// Decode plus a boundary map for span math. `offsets` has
    /// decoded-scalar-count + 1 entries: `offsets[i]` is the source scalar
    /// offset where decoded scalar `i` began, and the final entry is the
    /// input's scalar length — so a decoded range `lo..<hi` maps to source
    /// `offsets[lo]..<offsets[hi]`. Without this, spans computed on decoded
    /// text drift off the source by the length every entity collapsed.
    static func decodeWithOffsets(_ input: String) -> (decoded: String, offsets: [Int]) {
        let source = Array(input.unicodeScalars)
        var decoded: [Unicode.Scalar] = []
        var offsets: [Int] = []
        var i = 0
        while i < source.count {
            if source[i] == "&" {
                var semi: Int?
                var j = i + 1
                while j < source.count, j - i <= 12 {
                    if source[j] == ";" { semi = j; break }
                    j += 1
                }
                if let semi,
                   let replacement = resolve(
                    body: String(String.UnicodeScalarView(source[(i + 1)..<semi]))) {
                    for scalar in replacement.unicodeScalars {
                        decoded.append(scalar)
                        offsets.append(i)
                    }
                    i = semi + 1
                    continue
                }
            }
            decoded.append(source[i])
            offsets.append(i)
            i += 1
        }
        offsets.append(source.count)
        return (String(String.UnicodeScalarView(decoded)), offsets)
    }
}
