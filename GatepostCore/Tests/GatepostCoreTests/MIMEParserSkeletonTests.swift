import Foundation
import Testing
@testable import GatepostCore

/// Task 1 skeleton coverage: the parser loads the first fixture and returns a
/// usable, non-nil tree. Detector behavior is asserted in later tasks.
struct MIMEParserSkeletonTests {
    @Test("Parsing the basic zero-width fixture yields a non-empty message tree")
    func parsesBasicFixture() throws {
        let data = try Fixtures.rawMessage("001-zero-width-basic")
        let parsed = MIMEParser().parse(data)

        // Headers were separated and collected.
        #expect(!parsed.root.headers.isEmpty)
        #expect(parsed.root.firstHeaderValue(named: "Subject") == "Meeting notes")

        // Body was separated from the header block.
        #expect(!parsed.root.rawBody.isEmpty)

        // A well-formed text/plain message parses without diagnostics and is not
        // opaque.
        #expect(parsed.root.contentType?.isText == true)
        #expect(parsed.root.isOpaque == false)
        #expect(parsed.diagnostics.isEmpty)
    }

    @Test("Every fixture ships with a matching expected.json")
    func fixtureHasExpectation() throws {
        let expectation = try Fixtures.expectation("001-zero-width-basic")
        #expect(expectation.detectors.contains { $0.id == "zero-width" && $0.shouldFire })
    }
}
