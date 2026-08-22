import Foundation
import Testing

/// Loads `.eml` / `.expected.json` fixture pairs from the test bundle.
///
/// Fixtures are copied (not processed) into `Bundle.module` under a `Fixtures`
/// subdirectory, so the raw RFC 5322 bytes reach tests unmodified.
enum Fixtures {
    struct Expectation: Decodable {
        struct DetectorExpectation: Decodable {
            var id: String
            var shouldFire: Bool
            var spanContains: String?
        }

        var description: String?
        var detectors: [DetectorExpectation]
        /// Parser diagnostic codes this fixture must produce (malformed-MIME
        /// fixtures assert their failure mode here).
        var parseDiagnostics: [String]?
    }

    /// Raw bytes of `<name>.eml`.
    static func rawMessage(_ name: String) throws -> Data {
        let url = try require(name, ext: "eml")
        return try Data(contentsOf: url)
    }

    /// Decoded `<name>.expected.json`.
    static func expectation(_ name: String) throws -> Expectation {
        let url = try require(name, ext: "expected.json")
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(Expectation.self, from: data)
    }

    private static func require(_ name: String, ext: String) throws -> URL {
        guard let url = Bundle.module.url(
            forResource: name,
            withExtension: ext,
            subdirectory: "Fixtures"
        ) else {
            throw FixtureError.missing("\(name).\(ext)")
        }
        return url
    }

    enum FixtureError: Error, CustomStringConvertible {
        case missing(String)
        var description: String {
            switch self {
            case .missing(let file): return "Missing fixture: \(file)"
            }
        }
    }
}
