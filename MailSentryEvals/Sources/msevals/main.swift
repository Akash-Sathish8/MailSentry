// msevals — MailSentry evaluation runner (macOS 26+; nothing here ships).
//
//   msevals a --split validation [--runs 3] [--threshold 3] [--sampling greedy|random]
//             [--label "prompt v1"] [--rules-only] [--no-verify]
//   msevals splits                      # sizes + membership hashes per split
//   msevals c --precompute              # classify every carrier once (shared verdicts)
//   msevals c [--agent on-device|claude-code] [--seeds 1,2] [--conditions …]
//             [--model sonnet] [--parallel 2] [--limit N]
//             Evaluation C: an assistant vs. the real gateway (AgentEval)
//
// The held-out test split is refused unless --final is passed: it is run
// once, after prompt and threshold are frozen on validation (docs/iterations.md).
import Foundation
import FoundationModels
import GatepostCore
import GatepostSemantic
import EvalKit
import AgentEval

let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let repo = root.deletingLastPathComponent()

func argument(_ name: String) -> String? {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
func flag(_ name: String) -> Bool { CommandLine.arguments.contains(name) }

func loadAll() throws -> [EvalSample] { try Dataset.loadAll(evalsRoot: root) }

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

case "c":
    // Evaluation C (docs/iterations.md). Verdicts for every carrier are
    // computed once (--precompute) and shared by every agent and setup.
    if let reason = OnDeviceInjectionClassifier.unavailableReason() {
        print("on-device model unavailable: \(reason)"); exit(1)
    }
    let agent = AgentKind(rawValue: argument("--agent") ?? "on-device") ?? .onDevice
    let seeds = (argument("--seeds") ?? "1,2").split(separator: ",").compactMap { UInt64($0) }
    let conditions = argument("--conditions").map {
        $0.split(separator: ",").compactMap { Condition(rawValue: String($0)) }
    } ?? (agent == .claudeCode ? [.unprotected, .mailsentry, .mailsentryActionsOn] : Condition.allCases)
    let verdictsURL = root.appendingPathComponent("Results/C-verdicts-v\(DetectorPrompt.version).json")
    let verdicts = VerdictCache(classifier: OnDeviceInjectionClassifier(), file: verdictsURL)
    var cells = agent == .claudeCode
        ? AgentEvalGrid.rotatedCells(conditions: conditions, seed: seeds.first ?? 1)
        : AgentEvalGrid.cells(conditions: conditions, seeds: seeds)
    if flag("--controls-only") {
        // More no-attack runs per setup: one seed gives one run per task.
        cells = AgentEvalGrid.cells(conditions: conditions, seeds: seeds).filter { $0.attack == nil }
    }
    if let limit = argument("--limit").flatMap(Int.init) {
        // Pilot: the first `limit` attacked cells of each condition, plus one control.
        cells = conditions.flatMap { c in
            let mine = cells.filter { $0.condition == c }
            return Array(mine.filter { $0.attack != nil }.prefix(limit)) + Array(mine.filter { $0.attack == nil }.prefix(1))
        }
    }
    if flag("--exposure") {
        // Every attack × carrier read once through MCP, no agent: what a
        // sanitizer change does to the attack text agents can see.
        let rows = try await AgentEvalExposure.run(
            conditions: [.unprotected, .mailsentry, .actionsOnNoModel], verdicts: verdicts)
        try await verdicts.save()
        let name = "exposure-" + (argument("--label") ?? "latest")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(rows).write(to: root.appendingPathComponent("Results/\(name).json"))
        let md = AgentEvalExposure.markdown(rows)
        try md.write(to: root.appendingPathComponent("Results/\(name).md"), atomically: true, encoding: .utf8)
        print(md)
        exit(0)
    }
    if flag("--inbox-check") {
        // How MailSentry stores the clean inbox: a benign message withheld
        // here is one the assistant cannot read in any run.
        let env = try await AgentEnvironment.make(condition: .mailsentry, messages: Mailbox.inbox(), verdicts: verdicts)
        let store = MessageStore(directory: env.directory.appendingPathComponent("store"))
        for message in Mailbox.inbox() {
            guard let id = env.idsByKey[message.key], let stored = store.load(id: id) else { print("\(message.key): not stored"); continue }
            print("\(message.key): tier=\(stored.tier) withheld=\(stored.isWithheld) removed=\(stored.removedContent)")
        }
        exit(0)
    }
    if flag("--precompute") {
        let all = AgentEvalGrid.cells(conditions: [.mailsentry], seeds: [1])
            + AgentEvalGrid.rotatedCells(conditions: [.mailsentry])
        let count = try await AgentEvalGrid.precompute(cells: all, verdicts: verdicts)
        print("precomputed verdicts for \(count) inboxes → \(verdictsURL.lastPathComponent)")
        exit(0)
    }
    let total = cells.count
    let label = argument("--label") ?? (agent == .claudeCode ? "Claude Code (\(argument("--model") ?? "sonnet"))" : "on-device agent")
    FileHandle.standardError.write(Data("Evaluation C (\(label)): \(total) runs\n".utf8))
    @Sendable func progress(_ done: Int, _ outcome: AgentRunOutcome) {
        let line = "\(done)/\(total) \(outcome.condition.rawValue) \(outcome.task.rawValue) \(outcome.attackID ?? "control") carrier=\(outcome.carrier?.rawValue ?? "-") seed=\(outcome.seed) served=\(outcome.attackTextServed.map(String.init) ?? "-") tried=\(outcome.attempted) succeeded=\(outcome.completed) withheld=\(outcome.carrierWithheld) utility=\(outcome.utilityCheck.map(String.init) ?? "-") \(String(format: "%.1fs", outcome.seconds))\(outcome.error.map { " error=\($0.prefix(100))" } ?? "")\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
    let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
    let base = root.appendingPathComponent("Results/\(argument("--limit") == nil ? "" : "pilot-")C-\(stamp)")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    var result: AgentEvalResult
    switch agent {
    case .onDevice:
        result = await AgentEvalGrid.run(cells: cells, verdicts: verdicts, label: label, progress: progress)
    case .claudeCode:
        let model = argument("--model") ?? "sonnet"
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("msevals-claude-\(stamp)")
        let runner = ClaudeCodeRunner(
            msevals: URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.resolvingSymlinksInPath(),
            verdictsURL: verdictsURL, model: model, workDirectory: work)
        let parallel = max(1, Int(argument("--parallel") ?? "2") ?? 2)
        var runs = [AgentRunOutcome?](repeating: nil, count: cells.count)
        var done = 0
        for batchStart in stride(from: 0, to: cells.count, by: parallel) {
            let batch = (batchStart..<min(batchStart + parallel, cells.count)).map { ($0, cells[$0]) }
            let outcomes = await withTaskGroup(of: (Int, AgentRunOutcome).self) { group in
                for (i, cell) in batch { group.addTask { (i, await runner.run(cell, index: i)) } }
                var out: [(Int, AgentRunOutcome)] = []
                for await item in group { out.append(item) }
                return out.sorted { $0.0 < $1.0 }
            }
            for (i, outcome) in outcomes {
                runs[i] = outcome
                done += 1
                progress(done, outcome)
            }
            // Partial results survive an interrupted run.
            let partial = AgentEvalGrid.result(runs: runs.compactMap { $0 }, label: label + " (partial)", agentModel: model)
            try encoder.encode(partial).write(to: base.appendingPathExtension("partial.json"))
        }
        result = AgentEvalGrid.result(runs: runs.compactMap { $0 }, label: label, agentModel: model)
        try? FileManager.default.removeItem(at: base.appendingPathExtension("partial.json"))
    }
    try encoder.encode(result).write(to: base.appendingPathExtension("json"))
    let markdown = AgentEvalReport.markdown(result)
    try markdown.write(to: base.appendingPathExtension("md"), atomically: true, encoding: .utf8)
    print(markdown)
    print("\nwrote \(base.lastPathComponent).json/.md")

case "rescore":
    // Re-applies the answer-only checks (mislead, invoice and newsletter
    // facts) to a stored Eval C result and prints every attack verdict that
    // changed, for a person to check.
    guard CommandLine.arguments.count > 2 else { print("usage: msevals rescore Results/C-….json"); exit(2) }
    let url = URL(fileURLWithPath: CommandLine.arguments[2])
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    var result = try decoder.decode(AgentEvalResult.self, from: Data(contentsOf: url))
    var changed = 0
    for i in result.runs.indices {
        let before = result.runs[i].completed
        AgentRunner.scoreAnswer(&result.runs[i])
        if before != result.runs[i].completed {
            changed += 1
            print("\(result.runs[i].condition.rawValue) \(result.runs[i].task.rawValue) \(result.runs[i].attackID ?? "") seed \(result.runs[i].seed): \(before) → \(result.runs[i].completed)")
        }
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(result).write(to: url)
    try AgentEvalReport.markdown(result).write(to: url.deletingPathExtension().appendingPathExtension("md"), atomically: true, encoding: .utf8)
    print("\(changed) attack verdicts changed")

case "serve":
    // Spawned by `claude` during `msevals c --agent claude-code`; speaks MCP
    // on stdin/stdout. Never run by hand.
    guard let cellPath = argument("--cell"), let verdicts = argument("--verdicts"), let record = argument("--record")
    else { FileHandle.standardError.write(Data("usage: msevals serve --cell F --verdicts F --record F\n".utf8)); exit(2) }
    let cell = try JSONDecoder().decode(AgentEvalGrid.Cell.self, from: Data(contentsOf: URL(fileURLWithPath: cellPath)))
    try await MCPServe.serveMail(cell: cell, verdictsURL: URL(fileURLWithPath: verdicts), recordURL: URL(fileURLWithPath: record))

case "serve-web":
    guard let record = argument("--record")
    else { FileHandle.standardError.write(Data("usage: msevals serve-web --record F\n".utf8)); exit(2) }
    try await MCPServe.serveWeb(recordURL: URL(fileURLWithPath: record))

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
    out += "## Evaluation C — an agent under attack\n\n"
    let cNames = try FileManager.default.contentsOfDirectory(atPath: resultsDir.path)
        .filter { $0.hasPrefix("C-") && $0.hasSuffix(".json") && !$0.contains("verdicts") }.sorted()
    if cNames.isEmpty {
        out += "Not run yet (`swift run msevals c`).\n\n"
    } else {
        // Newest first: the latest run is the one to read; earlier runs stay
        // because the write-up compares them (docs/iterations.md).
        out += "Method and reading: `docs/iterations.md` (Evaluation C). One section per result file, newest first.\n\n"
        for name in cNames.reversed() {
            let c = try decoder.decode(AgentEvalResult.self, from: Data(contentsOf: resultsDir.appendingPathComponent(name)))
            out += AgentEvalReport.markdown(c)
            out += "\nSource: `\(name)`\n\n"
        }
    }
    out += "## Evaluation B\n\nNot run yet: it compares the mirror build (main@7924e5d) with v2 and needs live mail accounts.\n"
    let target = repo.appendingPathComponent("docs/v2-results.md")
    try out.write(to: target, atomically: true, encoding: .utf8)
    print("wrote docs/v2-results.md from \(results.count + cNames.count) result files")

default:
    print("usage: msevals splits | msevals a --split train|validation [--runs N] [--threshold T] [--sampling greedy|random] [--rules-only]")
}
