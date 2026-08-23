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
            var replacement: String?
            if body.hasPrefix("#x") || body.hasPrefix("#X") {
                if let value = UInt32(body.dropFirst(2), radix: 16), let scalar = Unicode.Scalar(value) {
                    replacement = String(scalar)
                }
            } else if body.hasPrefix("#") {
                if let value = UInt32(body.dropFirst()), let scalar = Unicode.Scalar(value) {
                    replacement = String(scalar)
                }
            } else {
                replacement = named[String(body)]
            }
            if let replacement {
                out += replacement
                rest = rest[rest.index(after: semi)...]
            } else {
                out.append(rest.removeFirst()) // unknown entity: keep verbatim
            }
        }
        out += rest
        return out
    }
}
