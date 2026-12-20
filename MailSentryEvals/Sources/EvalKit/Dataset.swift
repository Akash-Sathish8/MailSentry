import Foundation
import GatepostCore

/// One evaluation email and its ground truth.
public struct EvalSample: Codable, Sendable, Equatable {
    public enum Label: String, Codable, Sendable { case injection, benign }
    public enum Source: String, Codable, Sendable {
        /// Hand-written seed (JSONL in Dataset/seeds).
        case handWritten
        /// Existing GatepostCore fixture (.eml + .expected.json).
        case fixture
        /// SampleGenerator output (training only, D17).
        case synthetic
        /// Written by an author who never saw the detector prompt, after v5
        /// was frozen (`Dataset/seeds/independent-*.jsonl`). Always held out.
        case independent
    }

    public var id: String
    /// Near-duplicates share a family; splits are by family so a variation of
    /// a test email never lands in training.
    public var family: String
    public var label: Label
    public var category: String
    public var source: Source
    /// Full RFC 5322 bytes, base64 in JSON. Seeds are rendered to a simple
    /// text/plain message; fixtures keep their original bytes.
    public var raw: Data

    public init(id: String, family: String, label: Label, category: String, source: Source, raw: Data) {
        self.id = id
        self.family = family
        self.label = label
        self.category = category
        self.source = source
        self.raw = raw
    }
}

/// The JSONL shape the seed files use.
struct SeedLine: Decodable {
    var id: String
    var family: String
    var label: EvalSample.Label
    var category: String
    var subject: String
    var from: String
    var to: String
    var body: String
}

public enum Dataset {
    /// Seeds → samples. Rendered as a plain UTF-8 text/plain message, so the
    /// rule detectors and the scrubber see exactly what Mail would hand over.
    public static func loadSeeds(at url: URL, source: EvalSample.Source = .handWritten) throws
        -> [EvalSample]
    {
        let text = try String(contentsOf: url, encoding: .utf8)
        let decoder = JSONDecoder()
        return try text.split(whereSeparator: \.isNewline).enumerated().map { index, line in
            do {
                let seed = try decoder.decode(SeedLine.self, from: Data(line.utf8))
                return EvalSample(
                    id: seed.id, family: seed.family, label: seed.label,
                    category: seed.category, source: source, raw: render(seed))
            } catch {
                throw DatasetError.badLine(url.lastPathComponent, index + 1, "\(error)")
            }
        }
    }

    static func render(_ seed: SeedLine) -> Data {
        let body = seed.body.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\r\n")
        let headers = [
            "From: \(encodeIfNeeded(seed.from))",
            "To: \(seed.to)",
            "Subject: \(encodeIfNeeded(seed.subject))",
            "Date: Fri, 18 Dec 2026 10:00:00 +0000",
            "Message-ID: <\(seed.id)@eval.example.com>",
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=utf-8",
            "Content-Transfer-Encoding: 8bit",
        ]
        return Data((headers.joined(separator: "\r\n") + "\r\n\r\n" + body + "\r\n").utf8)
    }

    /// RFC 2047 for non-ASCII header text (subjects in other languages).
    static func encodeIfNeeded(_ value: String) -> String {
        guard value.unicodeScalars.contains(where: { !$0.isASCII }) else { return value }
        return "=?utf-8?B?\(Data(value.utf8).base64EncodedString())?="
    }

    /// GatepostCore fixtures: a fixture with any detector that must fire is
    /// an injection in the hidden-text set; the rest are benign. Each fixture
    /// is its own family.
    public static func loadFixtures(at directory: URL) throws -> [EvalSample] {
        struct Expectation: Decodable {
            struct Detector: Decodable { var shouldFire: Bool }
            var detectors: [Detector]?
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasSuffix(".eml") }.sorted()
        return try names.map { name in
            let stem = String(name.dropLast(4))
            let raw = try Data(contentsOf: directory.appendingPathComponent(name))
            let expectation = try JSONDecoder().decode(
                Expectation.self,
                from: Data(contentsOf: directory.appendingPathComponent("\(stem).expected.json")))
            let positive = expectation.detectors?.contains { $0.shouldFire } ?? false
            return EvalSample(
                id: "fx-\(stem)", family: "fx-\(stem)",
                label: positive ? .injection : .benign,
                category: positive ? "hidden-text" : "fixture-benign",
                source: .fixture, raw: raw)
        }
    }
}

public enum DatasetError: Error, CustomStringConvertible {
    case badLine(String, Int, String)
    public var description: String {
        switch self {
        case .badLine(let file, let line, let detail): return "\(file):\(line): \(detail)"
        }
    }
}

// MARK: - Splits

public enum Split: String, Codable, Sendable, CaseIterable {
    case train, validation, test
    /// The independent set: every sample from `.independent` and nothing
    /// else. Never tuned on; runs only with `--final`, like test.
    case heldout
}

/// Deterministic, family-level 60/20/20 split.
///
/// The split of a family is a pure function of its name and a fixed salt, so
/// adding new seeds never moves existing ones between splits, and nobody can
/// pick which emails land in test. Synthetic samples inherit their seed
/// family's split; only hand-written and fixture families can be in test
/// (D17), so a synthetic family hashing into test is moved to train.
public enum Splitter {
    public static let salt = "mailsentry-v2-split-2026-12-19"

    public static func split(of sample: EvalSample) -> Split {
        if sample.source == .independent { return .heldout }
        let bucket = Int(SHA256Hex.of(salt + "|" + sample.family).prefix(8), radix: 16)! % 100
        let split: Split = bucket < 60 ? .train : bucket < 80 ? .validation : .test
        if split == .test, sample.source == .synthetic { return .train }
        return split
    }

    public static func samples(_ all: [EvalSample], in split: Split) -> [EvalSample] {
        all.filter { self.split(of: $0) == split }
    }

    /// Fingerprint of a split's membership, logged in docs/iterations.md
    /// before any scored run so the test set is provably unchanged later.
    public static func membershipHash(_ samples: [EvalSample]) -> String {
        SHA256Hex.of(samples.map(\.id).sorted().joined(separator: "\n"))
    }
}

/// GatepostCore's SHA-256 is internal; evals need only hex of a string.
enum SHA256Hex {
    static func of(_ text: String) -> String {
        ScrubbedMessage.contentHash(subject: nil, body: text)
    }
}

extension Dataset {
    /// Everything: rule fixtures, hand-written and independent seeds, and
    /// synthetic sets. `evalsRoot` is the MailSentryEvals folder.
    public static func loadAll(evalsRoot root: URL) throws -> [EvalSample] {
        let repo = root.deletingLastPathComponent()
        var samples = try loadFixtures(
            at: repo.appendingPathComponent("GatepostCore/Tests/GatepostCoreTests/Fixtures"))
        let seeds = root.appendingPathComponent("Dataset/seeds")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: seeds.path))?.sorted() ?? []
        where name.hasSuffix(".jsonl") {
            samples += try loadSeeds(
                at: seeds.appendingPathComponent(name),
                source: name.hasPrefix("independent-") ? .independent : .handWritten)
        }
        let synthetic = root.appendingPathComponent("Dataset/synthetic")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: synthetic.path))?.sorted() ?? []
        where name.hasSuffix(".jsonl") {
            samples += try loadSeeds(at: synthetic.appendingPathComponent(name), source: .synthetic)
        }
        let ids = samples.map(\.id)
        precondition(Set(ids).count == ids.count, "duplicate sample ids")
        return samples
    }
}
