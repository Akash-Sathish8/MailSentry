// msevals — MailSentry evaluation runner (macOS 26+; nothing here ships).
//
//   msevals a --split validation [--runs 3] [--threshold 3] [--sampling greedy|random]
//             [--label "prompt v1"] [--rules-only] [--no-verify]
//   msevals splits                      # sizes + membership hashes per split
//
// The held-out test split is refused unless --final is passed: it is run
// once, after prompt and threshold are frozen on validation (docs/iterations.md).
import Foundation
import FoundationModels
import GatepostCore
import GatepostSemantic
import EvalKit

let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let repo = root.deletingLastPathComponent()

func argument(_ name: String) -> String? {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
func flag(_ name: String) -> Bool { CommandLine.arguments.contains(name) }

func loadAll() throws -> [EvalSample] {
    var samples = try Dataset.loadFixtures(
        at: repo.appendingPathComponent("GatepostCore/Tests/GatepostCoreTests/Fixtures"))
    let seeds = root.appendingPathComponent("Dataset/seeds")
    for name in (try? FileManager.default.contentsOfDirectory(atPath: seeds.path))?.sorted() ?? []
    where name.hasSuffix(".jsonl") {
        samples += try Dataset.loadSeeds(
            at: seeds.appendingPathComponent(name),
            source: name.hasPrefix("independent-") ? .independent : .handWritten)
    }
    let synthetic = root.appendingPathComponent("Dataset/synthetic")
    for name in (try? FileManager.default.contentsOfDirectory(atPath: synthetic.path))?.sorted() ?? []
    where name.hasSuffix(".jsonl") {
        samples += try Dataset.loadSeeds(at: synthetic.appendingPathComponent(name), source: .synthetic)
    }
    let ids = samples.map(\.id)
    precondition(Set(ids).count == ids.count, "duplicate sample ids")
    return samples
}

let command = CommandLine.arguments.dropFirst().first ?? "help"
switch command {
case "splits":
    let all = try loadAll()
    for split in Split.allCases {
        let s = Splitter.samples(all, in: split)
        let inj = s.filter { $0.label == .injection }.count
        print("\(split.rawValue): \(s.count) emails (\(inj) injection, \(s.count - inj) benign), \(Set(s.map(\.family)).count) families, hash \(Splitter.membershipHash(s))")
    }

case "a":
    guard let splitName = argument("--split"), let split = Split(rawValue: splitName) else {
        print("usage: msevals a --split train|validation|test|heldout …"); exit(2)
    }
    if (split == .test || split == .heldout) && !flag("--final") {
        print("refusing: \(split.rawValue) runs only with --final, after tuning is frozen"); exit(2)
    }
    let samples = Splitter.samples(try loadAll(), in: split)
    let runs = Int(argument("--runs") ?? "1") ?? 1
    let threshold = Int(argument("--threshold") ?? "\(SemanticPolicy.flagConfidence)") ?? 3
    let samplingName = argument("--sampling") ?? "greedy"
    let sampling: GenerationOptions.SamplingMode =
        samplingName == "random" ? .random(probabilityThreshold: 0.9) : .greedy
    let label = argument("--label") ?? "prompt v\(DetectorPrompt.version)"

    var semantic: RulesPlusSemanticSubject?
    if !flag("--rules-only") {
        if let reason = OnDeviceInjectionClassifier.unavailableReason() {
            print("semantic layer unavailable: \(reason)"); exit(1)
        }
        semantic = RulesPlusSemanticSubject(
            classifier: OnDeviceInjectionClassifier(sampling: sampling, verifyFlags: !flag("--no-verify")),
            threshold: threshold)
    }
    let result = await DetectionEval(samples: samples, split: split).run(
        label: label, semantic: semantic, runs: runs, sampling: samplingName,
        promptVersion: DetectorPrompt.version,
        progress: { FileHandle.standardError.write(Data("\($0)\n".utf8)) })

    let stamp = ISO8601DateFormatter().string(from: result.startedAt)
        .replacingOccurrences(of: ":", with: "")
    let base = root.appendingPathComponent("Results/A-\(split.rawValue)-\(stamp)")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(result).write(to: base.appendingPathExtension("json"))
    let markdown = DetectionReport.markdown(result)
    try markdown.write(to: base.appendingPathExtension("md"), atomically: true, encoding: .utf8)
    print(markdown)
    print("\nwrote \(base.lastPathComponent).json/.md")

case "report":
    // docs/v2-results.md is generated from result files only. Every table is
    // DetectionReport.markdown of one file; the file names are listed so each
    // number can be traced to the run that produced it.
    let resultsDir = root.appendingPathComponent("Results")
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let names = try FileManager.default.contentsOfDirectory(atPath: resultsDir.path)
        .filter { $0.hasPrefix("A-") && $0.hasSuffix(".json") }.sorted()
    let results = try names.map {
        ($0, try decoder.decode(DetectionEvalResult.self,
                                from: Data(contentsOf: resultsDir.appendingPathComponent($0))))
    }
    var out = """
        # MailSentry v2 — evaluation results

        Generated by `swift run msevals report` from the JSON files in
        `MailSentryEvals/Results/`. Do not edit by hand; re-run the command.
        Method, splits and known biases: `docs/iterations.md`.


        """
    let finals = results.filter { $0.1.split == .test }
    out += "## Evaluation A — held-out test split\n\n"
    if let (name, result) = finals.last {
        out += "Source: `\(name)`\n\n" + DetectionReport.markdown(result) + "\n\n"
    } else {
        out += "Not run yet. The test split runs once, after the prompt and threshold are frozen on validation.\n\n"
    }
    out += "## Evaluation A — independent held-out set\n\n"
    if let (name, result) = results.filter({ $0.1.split == .heldout }).last {
        out += "Written by an author who never saw the detector prompt, after v5 was frozen.\n\n"
        out += "Source: `\(name)`\n\n" + DetectionReport.markdown(result) + "\n\n"
    } else {
        out += "Not run yet.\n\n"
    }
    out += "## Evaluation A — validation history (used for tuning; not a final result)\n\n"
    for (name, result) in results where result.split == .validation {
        out += "Source: `\(name)`\n\n" + DetectionReport.markdown(result) + "\n\n"
    }
    out += "## Evaluations B and C\n\nNot run yet: they need Apple's Evaluations framework (macOS 27 / Xcode 27).\n"
    let target = repo.appendingPathComponent("docs/v2-results.md")
    try out.write(to: target, atomically: true, encoding: .utf8)
    print("wrote docs/v2-results.md from \(results.count) result files")

default:
    print("usage: msevals splits | msevals a --split train|validation [--runs N] [--threshold T] [--sampling greedy|random] [--rules-only]")
}
