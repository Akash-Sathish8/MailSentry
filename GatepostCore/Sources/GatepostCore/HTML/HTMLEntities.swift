import Foundation

/// Minimal entity decoding, used only to judge what hidden text *means*
/// (padding vs. substance). Source text shown in evidence keeps its entities
/// as written — the raw form is the honest evidence.
enum HTMLEntities {
    /// WHATWG names are case-sensitive: `&NewLine;` exists, `&newline;` does
    /// not. The whitespace/invisible names matter twice over — decoded, they
    /// are stripped by SignificantText (shrinking padding counts, which only
    /// ever *suppresses* findings), and they can no longer break a phrase in
    /// two ("ignore&NewLine;all&NewLine;previous…"). The punctuation names
    /// close the same evasion for exfil addresses ("helpdesk&commat;…").
    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": "\u{00A0}", "zwnj": "\u{200C}", "zwj": "\u{200D}",
        "shy": "\u{00AD}", "ensp": "\u{2002}", "emsp": "\u{2003}",
        "thinsp": "\u{2009}",
        "NewLine": "\n", "Tab": "\t",
        "ZeroWidthSpace": "\u{200B}", "NonBreakingSpace": "\u{00A0}",
        "lrm": "\u{200E}", "rlm": "\u{200F}",
        "hairsp": "\u{200A}", "puncsp": "\u{2008}", "numsp": "\u{2007}",
        "emsp13": "\u{2004}", "emsp14": "\u{2005}", "MediumSpace": "\u{205F}",
        "commat": "@", "colon": ":", "semi": ";", "sol": "/", "excl": "!",
        "quest": "?", "lbrack": "[", "rbrack": "]", "lpar": "(", "rpar": ")",
        "lowbar": "_", "period": ".",
    ]

    /// Longest supported body is "NonBreakingSpace" (16); the window is the
    /// distance from `&` to `;`, so body + 1. Both decode paths must use the
    /// same cap or spans computed on one drift off text decoded by the other.
    private static let maxEntityWindow = 18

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
                  rest.distance(from: rest.startIndex, to: semi) <= maxEntityWindow else {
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
                while j < source.count, j - i <= maxEntityWindow {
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
