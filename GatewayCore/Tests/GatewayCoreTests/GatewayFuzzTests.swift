import Foundation
import Testing
@testable import GatewayCore

/// Wire parsers face raw server bytes, so they get the same discipline as the
/// MIME parser: seeded mutations must never trap, and parsing must be
/// deterministic. Reaching the line after a parse call IS the no-trap
/// assertion — a crash aborts the process.
@Suite struct GatewayFuzzTests {
    static let seedCorpus: [String] = [
        "* OK [CAPABILITY IMAP4rev1 MOVE] ready\r\n",
        "* 1 FETCH (UID 5 FLAGS (\\Seen) RFC822.SIZE 2412 ENVELOPE (\"date\" {6}\r\nRésumé ((\"a\" NIL \"b\" \"c.invalid\")) NIL NIL NIL NIL NIL NIL \"<m@x.invalid>\"))\r\n",
        "* 1 FETCH (UID 5 BODY[] {16}\r\nSubject: x\r\n\r\nhi)\r\n",
        "a1 OK [READ-ONLY] done\r\n+ go ahead\r\n* SEARCH 1 2 3\r\n",
        "250-smtp.example.com\r\n250-AUTH PLAIN LOGIN\r\n250 8BITMIME\r\n354 go\r\n",
        "* LIST (\\HasNoChildren) \"/\" \"Sent \\\"Items\\\"\"\r\n",
    ]

    private func mutants(of original: [UInt8], rng: inout SplitMix64, count: Int) -> [[UInt8]] {
        var result: [[UInt8]] = []
        for _ in 0..<count {
            var bytes = original
            switch rng.int(below: 5) {
            case 0 where !bytes.isEmpty:  // byte flip
                bytes[rng.int(below: bytes.count)] ^= UInt8(1 << rng.int(below: 8))
            case 1:  // truncate
                bytes = Array(bytes.prefix(rng.int(below: max(1, bytes.count))))
            case 2:  // insert a hostile literal marker
                let marker = Array("{\(rng.int(below: 999_999_999))}\r\n".utf8)
                let at = rng.int(below: bytes.count + 1)
                bytes.insert(contentsOf: marker, at: at)
            case 3:  // sprinkle NULs and CRs
                for _ in 0..<8 where !bytes.isEmpty {
                    bytes[rng.int(below: bytes.count)] = [0x00, 0x0D, 0x7B][rng.int(below: 3)]
                }
            default:  // splice two corpus entries
                bytes += Array(Self.seedCorpus[rng.int(below: Self.seedCorpus.count)].utf8)
            }
            result.append(bytes)
        }
        return result
    }

    @Test func imapAssemblerAndParserNeverTrap() throws {
        var rng = SplitMix64(seed: 0x47617465_506F7374)  // "GatePost"
        for entry in Self.seedCorpus {
            for mutant in mutants(of: Array(entry.utf8), rng: &rng, count: 40) {
                var assembler = IMAPFrameAssembler()
                // Feed in awkward chunk sizes; oversized-line throws are the
                // documented contract, anything else must simply parse.
                var index = 0
                var responses: [RawIMAPResponse] = []
                while index < mutant.count {
                    let size = 1 + rng.int(below: 97)
                    let chunk = Data(mutant[index..<min(index + size, mutant.count)])
                    index += size
                    guard let parsed = try? assembler.append(chunk) else { break }
                    responses += parsed
                    if responses.count > 1000 { break }
                }
                for raw in responses {
                    _ = IMAPResponseParser.parse(raw)
                }
                // Determinism: same bytes, one chunk, same result.
                var second = IMAPFrameAssembler()
                if let again = try? second.append(Data(mutant)) {
                    var third = IMAPFrameAssembler()
                    #expect((try? third.append(Data(mutant))) == again)
                }
            }
        }
    }

    @Test func oversizedLiteralIsDiscardedNotBuffered() throws {
        var assembler = IMAPFrameAssembler()
        // Marker far beyond the cap: the shape survives, the payload doesn't,
        // and memory stays bounded because discard mode never buffers.
        var responses = try assembler.append(
            Data("* 1 FETCH (UID 5 BODY[] {999999999}\r\n".utf8))
        #expect(responses.isEmpty)
        // Stream the "literal" in pieces without allocating it all.
        let filler = Data(repeating: 0x41, count: 1 << 16)
        var remaining = 999_999_999
        while remaining > 0 {
            let take = min(filler.count, remaining)
            responses = try assembler.append(filler.prefix(take))
            remaining -= take
        }
        let final = try assembler.append(Data(")\r\n".utf8))
        #expect(final.count == 1)
        #expect(final[0].truncatedLiteral)
        #expect(final[0].literals == [Data()])
    }

    @Test func nulBytesInResponsesAreTolerated() {
        let raw = RawIMAPResponse(segments: ["* OK re\u{0}ady"])
        _ = IMAPResponseParser.parse(raw)  // no trap is the assertion
    }
}
