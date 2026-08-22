import Foundation

/// Splits a multipart body into its parts at boundary delimiter lines
/// (RFC 2046 §5.1.1). Byte-level and tolerant: bare-LF endings are accepted,
/// and a missing terminator yields the collected parts plus a flag instead of
/// a failure.
///
/// Matching is strict about the line shape — after `--boundary` only optional
/// whitespace (delimiter) or `--` (terminator) may follow. That strictness is
/// load-bearing: a nested part whose boundary shares a prefix with an
/// ancestor's must not be split by the ancestor's scanner.
enum MultipartSplitter {
    struct SplitResult {
        var parts: [Data] = []
        var preamble = Data()
        var epilogue = Data()
        var sawAnyBoundary = false
        var sawEndBoundary = false
    }

    static func split(body: Data, boundary: String) -> SplitResult {
        let bytes = [UInt8](body)
        let delimiter = Array("--\(boundary)".utf8)
        var result = SplitResult()
        var currentPartStart: Int? // nil while still in the preamble

        // The CRLF (or LF) immediately before a delimiter line belongs to the
        // delimiter, not to the part content.
        func closePart(endingAt delimiterLineStart: Int) {
            guard let start = currentPartStart else {
                result.preamble = Data(bytes[0..<delimiterLineStart])
                return
            }
            var end = delimiterLineStart
            if end > start && bytes[end - 1] == 0x0A {
                end -= 1
                if end > start && bytes[end - 1] == 0x0D { end -= 1 }
            }
            result.parts.append(Data(bytes[start..<end]))
        }

        var lineStart = 0
        while lineStart < bytes.count {
            var lineEnd = lineStart
            while lineEnd < bytes.count && bytes[lineEnd] != 0x0A { lineEnd += 1 }
            var contentEnd = lineEnd
            if contentEnd > lineStart && bytes[contentEnd - 1] == 0x0D { contentEnd -= 1 }

            let lineLength = contentEnd - lineStart
            if lineLength >= delimiter.count,
               bytes[lineStart..<(lineStart + delimiter.count)].elementsEqual(delimiter) {
                let rest = bytes[(lineStart + delimiter.count)..<contentEnd]

                if rest.count >= 2, rest[rest.startIndex] == UInt8(ascii: "-"),
                   rest[rest.index(after: rest.startIndex)] == UInt8(ascii: "-") {
                    let afterDashes = rest.dropFirst(2)
                    if afterDashes.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) {
                        // Terminator: close the open part, capture the epilogue.
                        closePart(endingAt: lineStart)
                        result.sawAnyBoundary = true
                        result.sawEndBoundary = true
                        if lineEnd + 1 < bytes.count {
                            result.epilogue = Data(bytes[(lineEnd + 1)...])
                        }
                        return result
                    }
                }

                if rest.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) {
                    // Delimiter: close the previous region, open the next part.
                    closePart(endingAt: lineStart)
                    result.sawAnyBoundary = true
                    currentPartStart = min(lineEnd + 1, bytes.count)
                }
                // Neither shape → an ordinary content line that happens to
                // start with the delimiter bytes (e.g. a longer boundary of a
                // nested part). Fall through.
            }
            lineStart = lineEnd + 1
        }

        // EOF without a terminator: keep what we have.
        if let start = currentPartStart {
            result.parts.append(Data(bytes[start...]))
        } else if !result.sawAnyBoundary {
            result.preamble = body
        }
        return result
    }
}
