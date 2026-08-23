import Foundation

/// Token from the flat HTML scan. Ranges are **Unicode-scalar offsets into the
/// part's `decodedText`** — the same coordinate system as `Span`, so a finding
/// can point straight at the raw HTML source it came from.
enum HTMLToken {
    case startTag(name: String, attributes: [(name: String, value: String)], selfClosing: Bool, range: Range<Int>)
    case endTag(name: String, range: Range<Int>)
    case text(range: Range<Int>)
    /// Interior of a comment (between `<!--` and `-->`).
    case comment(range: Range<Int>)
}

/// Flat, tolerant HTML tokenizer — deliberately not a DOM. Email HTML is
/// too broken for strict parsing, and detectors only need tag boundaries,
/// attributes, and text runs with source positions. Quirks accepted: unquoted/
/// single-quoted/valueless attributes, `<` that isn't a tag start, unterminated
/// tags at EOF, raw-text `<script>`/`<style>` bodies.
enum HTMLScanner {
    static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input",
        "link", "meta", "source", "track", "wbr",
    ]

    static func tokenize(_ html: String) -> [HTMLToken] {
        let scalars = Array(html.unicodeScalars)
        var tokens: [HTMLToken] = []
        var i = 0

        func isLetter(_ s: Unicode.Scalar) -> Bool {
            (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value)
        }
        func isWS(_ s: Unicode.Scalar) -> Bool {
            s == " " || s == "\t" || s == "\n" || s == "\r"
        }

        while i < scalars.count {
            guard scalars[i] == "<" else {
                let start = i
                while i < scalars.count && scalars[i] != "<" { i += 1 }
                tokens.append(.text(range: start..<i))
                continue
            }

            // "<!--" comment
            if i + 3 < scalars.count, scalars[i + 1] == "!", scalars[i + 2] == "-", scalars[i + 3] == "-" {
                let interiorStart = i + 4
                var j = interiorStart
                while j + 2 < scalars.count
                    && !(scalars[j] == "-" && scalars[j + 1] == "-" && scalars[j + 2] == ">") {
                    j += 1
                }
                if j + 2 < scalars.count {
                    tokens.append(.comment(range: interiorStart..<j))
                    i = j + 3
                } else {
                    // Unterminated comment: interior runs to EOF.
                    tokens.append(.comment(range: interiorStart..<scalars.count))
                    i = scalars.count
                }
                continue
            }

            // "<!doctype", "<?xml" and friends: skip to '>'
            if i + 1 < scalars.count, scalars[i + 1] == "!" || scalars[i + 1] == "?" {
                var j = i + 2
                while j < scalars.count && scalars[j] != ">" { j += 1 }
                i = min(j + 1, scalars.count)
                continue
            }

            // "</name>" end tag
            if i + 1 < scalars.count, scalars[i + 1] == "/" {
                var j = i + 2
                var name = ""
                while j < scalars.count && (isLetter(scalars[j]) || scalars[j].properties.numericType != nil || scalars[j] == "-") {
                    name.unicodeScalars.append(scalars[j])
                    j += 1
                }
                while j < scalars.count && scalars[j] != ">" { j += 1 }
                let end = min(j + 1, scalars.count)
                if name.isEmpty {
                    tokens.append(.text(range: i..<end))
                } else {
                    tokens.append(.endTag(name: name.lowercased(), range: i..<end))
                }
                i = end
                continue
            }

            // "<name ...>" start tag
            if i + 1 < scalars.count, isLetter(scalars[i + 1]) {
                let tagStart = i
                var j = i + 1
                var name = ""
                while j < scalars.count && (isLetter(scalars[j]) || scalars[j].properties.numericType != nil || scalars[j] == "-") {
                    name.unicodeScalars.append(scalars[j])
                    j += 1
                }

                var attributes: [(name: String, value: String)] = []
                var selfClosing = false
                while j < scalars.count {
                    while j < scalars.count && isWS(scalars[j]) { j += 1 }
                    guard j < scalars.count else { break }
                    if scalars[j] == ">" { break }
                    if scalars[j] == "/" {
                        // Only a trailing "/>" (optionally spaced) is self-closing.
                        // A '/' anywhere else — a bare slash, or one in an
                        // unquoted value — is ignored by real parsers, so it must
                        // not mark the tag self-closing.
                        var k = j + 1
                        while k < scalars.count && isWS(scalars[k]) { k += 1 }
                        if k < scalars.count && scalars[k] == ">" { selfClosing = true }
                        j += 1
                        continue
                    }

                    var attrName = ""
                    while j < scalars.count && !isWS(scalars[j])
                        && scalars[j] != "=" && scalars[j] != ">" && scalars[j] != "/" {
                        attrName.unicodeScalars.append(scalars[j])
                        j += 1
                    }
                    if attrName.isEmpty { j += 1; continue }
                    while j < scalars.count && isWS(scalars[j]) { j += 1 }

                    var value = ""
                    if j < scalars.count && scalars[j] == "=" {
                        j += 1
                        while j < scalars.count && isWS(scalars[j]) { j += 1 }
                        if j < scalars.count && (scalars[j] == "\"" || scalars[j] == "'") {
                            let quote = scalars[j]
                            j += 1
                            while j < scalars.count && scalars[j] != quote {
                                value.unicodeScalars.append(scalars[j])
                                j += 1
                            }
                            if j < scalars.count { j += 1 } // closing quote
                        } else {
                            while j < scalars.count && !isWS(scalars[j]) && scalars[j] != ">" {
                                value.unicodeScalars.append(scalars[j])
                                j += 1
                            }
                        }
                    }
                    attributes.append((attrName.lowercased(), value))
                }

                let tagEnd = j < scalars.count ? j + 1 : scalars.count
                let lowered = name.lowercased()
                tokens.append(.startTag(
                    name: lowered,
                    attributes: attributes,
                    selfClosing: selfClosing,
                    range: tagStart..<tagEnd
                ))
                i = tagEnd

                // script/style: raw text until the matching close tag.
                if !selfClosing && (lowered == "script" || lowered == "style") {
                    let rawStart = i
                    let closer = Array("</\(lowered)".unicodeScalars)
                    var k = i
                    outer: while k < scalars.count {
                        if scalars[k] == "<" && k + closer.count <= scalars.count {
                            var matches = true
                            for (offset, c) in closer.enumerated() {
                                let s = scalars[k + offset]
                                let folded = s.properties.lowercaseMapping.unicodeScalars.first ?? s
                                if folded != c { matches = false; break }
                            }
                            if matches { break outer }
                        }
                        k += 1
                    }
                    if k > rawStart {
                        tokens.append(.text(range: rawStart..<k))
                    }
                    i = k
                }
                continue
            }

            // Lone '<' that starts nothing: literal text.
            tokens.append(.text(range: i..<i + 1))
            i += 1
        }

        return tokens
    }
}
