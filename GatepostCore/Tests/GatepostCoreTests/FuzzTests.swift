import Foundation
import Testing
@testable import GatepostCore

/// Mutates every fixture along several axes and asserts the parser and scanner
/// never trap, that parsing is deterministic, and that any findings still honor
/// the excerpt cap. The spec requires this: "a fuzz harness that mutates
/// fixtures and asserts the parser returns (partial tree + errors) without
/// crashing."
///
/// Determinism is load-bearing: each fixture's mutation stream is seeded from
/// its own name (base seed XOR FNV-1a of the name), so adding or removing a
/// fixture never shifts any other fixture's stream, and a failure prints a seed
/// that replays the exact input. Reaching the line after a `parse`/`scan` call
/// *is* the no-trap assertion — a crash would abort the process.
struct FuzzTests {
    /// Fixed so runs are byte-for-byte reproducible across machines and CI.
    static let baseSeed: UInt64 = 0x4D61696C53656E74 // "MailSent"

    @Test("Mutated fixtures never trap the parser or scanner", arguments: try! Fixtures.allFixtureNames())
    func fuzz(fixture: String) throws {
        let original = try Fixtures.rawMessage(fixture)
        var rng = SplitMix64(seed: Self.baseSeed ^ SplitMix64.hash(fixture))
        let scanner = MessageScanner()

        func check(_ mutant: Data, verifyDeterminism: Bool) {
            let parsed = MIMEParser().parse(mutant)
            if verifyDeterminism {
                // ParsedMessage is Equatable and parse() stamps nothing, so a
                // second parse of the same bytes must be identical.
                #expect(MIMEParser().parse(mutant) == parsed)
            }
            let verdict = scanner.scan(parsed: parsed)
            for finding in verdict.findings {
                #expect((finding.evidenceExcerpt?.count ?? 0) <= EvidenceExcerpt.maxLength,
                        "excerpt over cap for \(fixture)")
            }
        }

        // 1. Truncation at every stride offset (generalizes the old single-
        //    fixture truncation test). Determinism checked on every 4th cut.
        let stride = max(1, original.count / 64)
        var offset = 0
        var truncationIndex = 0
        while offset <= original.count {
            check(original.prefix(offset), verifyDeterminism: truncationIndex % 4 == 0)
            offset += stride
            truncationIndex += 1
        }

        // 2. Seeded single-byte XOR flips.
        for _ in 0..<32 where !original.isEmpty {
            var bytes = [UInt8](original)
            let pos = rng.int(below: bytes.count)
            bytes[pos] ^= UInt8(1 << rng.int(below: 8))
            check(Data(bytes), verifyDeterminism: true)
        }

        // 3. Boundary corruption: mangle the MIME delimiters directly.
        for mutant in boundaryMutants(of: original, rng: &rng) {
            check(mutant, verifyDeterminism: true)
        }

        // 4. Header mangling (bytes before the first blank line).
        for mutant in headerMutants(of: original, rng: &rng) {
            check(mutant, verifyDeterminism: true)
        }

        // 5. Charset lies.
        for mutant in charsetMutants(of: original) {
            check(mutant, verifyDeterminism: true)
        }
    }

    // MARK: - Mutators (all operate on raw bytes, tolerant of any input)

    private func boundaryMutants(of data: Data, rng: inout SplitMix64) -> [Data] {
        var out: [Data] = []
        let bytes = [UInt8](data)
        // Find "--" delimiter line starts and the "boundary=" token in bytes.
        if let range = data.range(of: Data("boundary=".utf8)) {
            // Flip one character of the declared boundary token.
            var m = bytes
            let tokenStart = range.upperBound
            if tokenStart < m.count {
                m[tokenStart] ^= 0x20
                out.append(Data(m))
            }
        }
        if let dashes = data.range(of: Data("--".utf8)) {
            // Delete the leading "--" of the first delimiter.
            var m = bytes
            m.removeSubrange(dashes.lowerBound..<dashes.upperBound)
            out.append(Data(m))
            // Duplicate the delimiter region.
            let end = min(dashes.upperBound + 40, bytes.count)
            out.append(Data(bytes + bytes[dashes.lowerBound..<end]))
        }
        return out
    }

    private func headerMutants(of data: Data, rng: inout SplitMix64) -> [Data] {
        let bytes = [UInt8](data)
        // Header region ends at the first CRLFCRLF or LFLF.
        let headerEnd = data.range(of: Data("\r\n\r\n".utf8))?.lowerBound
            ?? data.range(of: Data("\n\n".utf8))?.lowerBound
            ?? bytes.count
        guard headerEnd > 0 else { return [] }

        var out: [Data] = []
        // Remove a colon in the header region (breaks a field).
        if let colon = bytes[0..<headerEnd].firstIndex(of: UInt8(ascii: ":")) {
            var m = bytes
            m.remove(at: colon)
            out.append(Data(m))
        }
        // Inject a NUL and a high byte mid-header.
        var injected = bytes
        let pos = rng.int(below: headerEnd)
        injected.insert(contentsOf: [0x00, 0x80], at: pos)
        out.append(Data(injected))
        // Remove the header/body separator entirely.
        if let sep = data.range(of: Data("\r\n\r\n".utf8)) ?? data.range(of: Data("\n\n".utf8)) {
            var m = bytes
            m.removeSubrange(sep.lowerBound..<sep.upperBound)
            out.append(Data(m))
        }
        return out
    }

    private func charsetMutants(of data: Data) -> [Data] {
        guard let range = data.range(of: Data("charset=".utf8)) else { return [] }
        // Replace everything from charset= to the next CR/LF/';' with a lie.
        let bytes = [UInt8](data)
        var end = range.upperBound
        while end < bytes.count, bytes[end] != 0x0D, bytes[end] != 0x0A, bytes[end] != UInt8(ascii: ";") {
            end += 1
        }
        return ["utf-99", "", String(repeating: "x", count: 64)].map { lie in
            var m = bytes
            m.replaceSubrange(range.upperBound..<end, with: Array(lie.utf8))
            return Data(m)
        }
    }
}
