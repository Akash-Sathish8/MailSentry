import Foundation
import Testing
import GatepostCore
@testable import GatewayCore

/// Sweeps the ENTIRE GatepostCore fixture corpus (attacks + benigns +
/// malformed) through the gateway sanitizer and asserts the agent-facing
/// invariants:
///  1. No invisible scalar ever reaches a sanitized body.
///  2. Every fixture whose expectation says a detector fires surfaces that
///     to the agent (removed_content / non-clean tier).
///  3. Benign fixtures never show a redaction placeholder — false redactions
///     on newsletters would be v2's version of v1's false-flag problem.
///
/// The corpus lives in the sibling package; resolved via #filePath, which is
/// stable for `swift test` from the repo checkout.
@Suite struct SanitizerCorpusTests {
    struct Expectation: Decodable {
        struct DetectorExpectation: Decodable {
            var id: String
            var shouldFire: Bool
        }
        var detectors: [DetectorExpectation]?
    }

    static func fixturesDirectory() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // GatewayCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // GatewayCore
            .deletingLastPathComponent()  // repo root
            .appendingPathComponent("GatepostCore/Tests/GatepostCoreTests/Fixtures")
    }

    static func corpusNames() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: fixturesDirectory(), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "eml" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted()
    }

    // A conservative subset of what VisibleText strips — every one of these
    // in an agent-visible body is a sanitization failure outright.
    static let forbiddenScalars: Set<UInt32> = {
        var set: Set<UInt32> = [0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF]
        for value in 0xE0000...0xE007F { set.insert(UInt32(value)) }
        return set
    }()

    @Test(arguments: corpusNames())
    func corpusFixtureSanitizesSafely(name: String) throws {
        let directory = Self.fixturesDirectory()
        let raw = try Data(contentsOf: directory.appendingPathComponent("\(name).eml"))
        let (content, verdict, _) = MessageSanitizer().sanitize(raw: raw)

        if let body = content.bodyText {
            let leaked = body.unicodeScalars.filter { Self.forbiddenScalars.contains($0.value) }
            #expect(leaked.isEmpty, "\(name): \(leaked.count) invisible scalar(s) reached the agent body")
        }

        guard let expectationData = try? Data(
            contentsOf: directory.appendingPathComponent("\(name).expected.json")),
            let expectation = try? JSONDecoder().decode(Expectation.self, from: expectationData),
            let detectors = expectation.detectors
        else {
            return  // malformed-MIME fixtures without detector expectations
        }

        let expectedFiring = Set(detectors.filter(\.shouldFire).map(\.id))
        if !expectedFiring.isEmpty {
            #expect(
                content.tier != .clean && !content.removedContent.isEmpty,
                "\(name): expected \(expectedFiring.sorted()) to surface, got tier=\(content.tier) removed=\(content.removedContent)")
            #expect(
                expectedFiring.isSubset(of: Set(verdict.findings.map(\.detectorID))),
                "\(name): sanitizer verdict missing \(expectedFiring.subtracting(verdict.findings.map(\.detectorID)))")
        } else {
            #expect(
                content.bodyText?.contains("[MailSentry removed hidden content") != true,
                "\(name): benign fixture got a visible redaction placeholder")
        }
    }
}
