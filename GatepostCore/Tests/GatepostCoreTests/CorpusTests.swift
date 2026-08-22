import Foundation
import Testing
@testable import GatepostCore

/// The corpus runner: every fixture's `.expected.json` is enforced here,
/// automatically, forever. Adding a fixture pair is all it takes to get
/// coverage; forgetting the pair fails the pairing test.
///
/// Semantics:
/// - every expectation's detector id must exist in `MessageScanner.defaultDetectors`
///   (a typo'd or unimplemented id fails loudly rather than vacuously passing);
/// - `shouldFire` must match exactly;
/// - `spanContains` is asserted against the finding's `evidenceExcerpt` (span
///   plus context — fixture 001's needle is adjacent text, by design);
/// - `parseDiagnostics` lists codes that must all be present; an explicitly
///   empty list asserts a diagnostics-free parse; an absent field asserts nothing;
/// - global invariants hold for every finding of every fixture: resolvable
///   partPath, in-bounds span, excerpt within the cap.
struct CorpusTests {
    @Test("Every .eml has an .expected.json and vice versa")
    func pairingIsComplete() throws {
        #expect(try Fixtures.allFixtureNames().count >= 19)
    }

    @Test("Fixture corpus", arguments: try! Fixtures.allFixtureNames())
    func corpus(fixture: String) throws {
        let raw = try Fixtures.rawMessage(fixture)
        let expectation = try Fixtures.expectation(fixture)

        let parsed = MIMEParser().parse(raw)
        let verdict = MessageScanner().scan(parsed: parsed)

        let registeredIDs = Set(MessageScanner.defaultDetectors.map { type(of: $0).identifier })

        for detectorExpectation in expectation.detectors {
            #expect(
                registeredIDs.contains(detectorExpectation.id),
                "\(fixture): expectation references unregistered detector \(detectorExpectation.id)"
            )
            let matching = verdict.findings.filter { $0.detectorID == detectorExpectation.id }
            #expect(
                matching.isEmpty != detectorExpectation.shouldFire,
                "\(fixture): \(detectorExpectation.id) shouldFire=\(detectorExpectation.shouldFire), findings=\(matching.count)"
            )
            if detectorExpectation.shouldFire, let needle = detectorExpectation.spanContains {
                #expect(
                    matching.compactMap(\.evidenceExcerpt).contains { $0.contains(needle) },
                    "\(fixture): no \(detectorExpectation.id) excerpt contains \"\(needle)\""
                )
            }
        }

        if let codes = expectation.parseDiagnostics {
            if codes.isEmpty {
                #expect(verdict.diagnostics.isEmpty, "\(fixture): expected a diagnostics-free parse")
            } else {
                for code in codes {
                    #expect(
                        verdict.diagnostics.contains { $0.code == code },
                        "\(fixture): missing parse diagnostic \(code)"
                    )
                }
            }
        }

        for finding in verdict.findings {
            let part = parsed.part(atPath: finding.span.partPath)
            #expect(part != nil, "\(fixture): unresolvable partPath \(finding.span.partPath)")
            if let text = part?.decodedText {
                let scalarCount = text.unicodeScalars.count
                #expect(
                    finding.span.start >= 0
                        && finding.span.start <= finding.span.end
                        && finding.span.end <= scalarCount,
                    "\(fixture): span \(finding.span.start)..<\(finding.span.end) out of bounds (\(scalarCount) scalars)"
                )
            }
            if let excerpt = finding.evidenceExcerpt {
                #expect(excerpt.count <= EvidenceExcerpt.maxLength, "\(fixture): excerpt exceeds cap")
            }
        }
    }
}
