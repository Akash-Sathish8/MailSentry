import Foundation
import Testing
@testable import GatepostCore

/// Reports per-detector precision and recall over the *whole* corpus (attacks
/// and benigns together — the spec forbids reporting either in isolation). This
/// test always passes; its value is the printed table in the CI log, which is
/// how regressions in the false-positive rate surface as the corpus grows.
///
/// A fixture that does not mention a detector counts as a benign (`shouldFire:
/// false`) case for that detector — that is exactly why every benign fixture
/// lists all five detector ids explicitly.
struct CorpusStatsTests {
    @Test("Per-detector precision/recall over the full corpus")
    func report() throws {
        let names = try Fixtures.allFixtureNames()
        let detectorIDs = MessageScanner.defaultDetectors.map { type(of: $0).identifier }

        struct Tally { var tp = 0, fp = 0, fn = 0, tn = 0 }
        var byDetector: [String: Tally] = [:]
        for id in detectorIDs { byDetector[id] = Tally() }

        for name in names {
            let raw = try Fixtures.rawMessage(name)
            let expectation = try Fixtures.expectation(name)
            let verdict = MessageScanner().scan(parsed: MIMEParser().parse(raw))
            let firedIDs = Set(verdict.findings.map(\.detectorID))
            let expectFire = Dictionary(
                expectation.detectors.map { ($0.id, $0.shouldFire) },
                uniquingKeysWith: { a, _ in a })

            for id in detectorIDs {
                let expected = expectFire[id] ?? false
                let actual = firedIDs.contains(id)
                switch (expected, actual) {
                case (true, true): byDetector[id]?.tp += 1
                case (false, true): byDetector[id]?.fp += 1
                case (true, false): byDetector[id]?.fn += 1
                case (false, false): byDetector[id]?.tn += 1
                }
            }
        }

        func ratio(_ num: Int, _ den: Int) -> String {
            den == 0 ? "n/a" : String(format: "%.3f", Double(num) / Double(den))
        }
        var lines = ["", "Corpus stats over \(names.count) fixtures:"]
        for id in detectorIDs {
            let t = byDetector[id] ?? Tally()
            lines.append(
                "  \(id): precision=\(ratio(t.tp, t.tp + t.fp)) recall=\(ratio(t.tp, t.tp + t.fn)) "
                + "(tp=\(t.tp) fp=\(t.fp) fn=\(t.fn) tn=\(t.tn))")
        }
        print(lines.joined(separator: "\n"))
        #expect(Bool(true))
    }
}
