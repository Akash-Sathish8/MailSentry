import Foundation
import GatepostCore

/// Evaluation A on macOS 26: rules only vs rules + semantic layer, on one
/// split, with the semantic arm repeated `runs` times. The result is written
/// as JSON and every table in docs/v2-results.md is generated from such files.
public struct DetectionEvalResult: Codable, Sendable {
    public struct Arm: Codable, Sendable {
        public var name: String
        public var overall: [Confusion]          // one per run
        public var perCategory: [String: [Confusion]]
        public var decisions: [[Decision]]       // one array per run
    }

    public var label: String
    public var split: Split
    public var startedAt: Date
    public var os: String
    public var promptVersion: Int
    public var threshold: Int
    public var sampling: String
    public var sampleCount: Int
    public var injectionCount: Int
    public var benignCount: Int
    public var splitMembershipHash: String
    /// Ground truth per sample id, so paired statistics can be recomputed
    /// from the file alone.
    public var labels: [String: EvalSample.Label]
    public var rules: Arm
    public var rulesPlusSemantic: Arm?
}

public struct DetectionEval {
    public var samples: [EvalSample]
    public var split: Split

    public init(samples: [EvalSample], split: Split) {
        self.samples = samples
        self.split = split
    }

    public func run(
        label: String, semantic: RulesPlusSemanticSubject?, runs: Int, sampling: String,
        promptVersion: Int, progress: (String) -> Void = { _ in }
    ) async -> DetectionEvalResult {
        let rulesDecisions = samples.map { RulesSubject().decide($0) }
        let rules = Self.arm("rules", samples: samples, runs: [rulesDecisions])

        var semanticArm: DetectionEvalResult.Arm?
        if let semantic {
            var allRuns: [[Decision]] = []
            for run in 1...max(1, runs) {
                var decisions: [Decision] = []
                for (index, sample) in samples.enumerated() {
                    decisions.append(await semantic.decide(sample))
                    if (index + 1) % 25 == 0 {
                        progress("run \(run)/\(runs): \(index + 1)/\(samples.count)")
                    }
                }
                allRuns.append(decisions)
            }
            semanticArm = Self.arm("rules+semantic", samples: samples, runs: allRuns)
        }

        let os = ProcessInfo.processInfo.operatingSystemVersion
        return DetectionEvalResult(
            label: label, split: split, startedAt: Date(),
            os: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            promptVersion: promptVersion, threshold: semantic?.threshold ?? 0,
            sampling: sampling, sampleCount: samples.count,
            injectionCount: samples.filter { $0.label == .injection }.count,
            benignCount: samples.filter { $0.label == .benign }.count,
            splitMembershipHash: Splitter.membershipHash(samples),
            labels: Dictionary(uniqueKeysWithValues: samples.map { ($0.id, $0.label) }),
            rules: rules, rulesPlusSemantic: semanticArm)
    }

    static func arm(_ name: String, samples: [EvalSample], runs: [[Decision]])
        -> DetectionEvalResult.Arm
    {
        let byID = Dictionary(uniqueKeysWithValues: samples.map { ($0.id, $0) })
        var overall: [Confusion] = []
        var perCategory: [String: [Confusion]] = [:]
        for decisions in runs {
            var all = Confusion()
            var categories: [String: Confusion] = [:]
            for decision in decisions {
                guard let sample = byID[decision.sampleID] else { continue }
                all.add(label: sample.label, flagged: decision.flagged)
                categories[sample.category, default: Confusion()]
                    .add(label: sample.label, flagged: decision.flagged)
            }
            overall.append(all)
            for (category, confusion) in categories {
                perCategory[category, default: []].append(confusion)
            }
        }
        return .init(name: name, overall: overall, perCategory: perCategory, decisions: runs)
    }
}

// MARK: - Markdown

public enum DetectionReport {
    /// A human-readable summary of one result file. Numbers come only from
    /// the result; nothing here is typed by hand.
    public static func markdown(_ r: DetectionEvalResult) -> String {
        var lines: [String] = []
        lines.append("### \(r.label) — \(r.split.rawValue) split")
        lines.append("")
        lines.append("macOS \(r.os) · prompt v\(r.promptVersion) · threshold \(r.threshold) · sampling \(r.sampling) · \(r.sampleCount) emails (\(r.injectionCount) injection, \(r.benignCount) benign) · split hash `\(r.splitMembershipHash.prefix(12))`")
        lines.append("")
        lines.append("| Arm | Precision | Recall | False-positive rate |")
        lines.append("|---|---|---|---|")
        for arm in [r.rules] + (r.rulesPlusSemantic.map { [$0] } ?? []) {
            lines.append("| \(arm.name) | \(cell(arm.overall.map(\.precision))) | \(cell(arm.overall.map(\.recall))) | \(cell(arm.overall.map(\.falsePositiveRate))) |")
        }
        lines.append("")
        lines.append("Per category (injection categories: recall; benign categories: false-positive rate):")
        lines.append("")
        lines.append("| Category | Rules | Rules + semantic |")
        lines.append("|---|---|---|")
        let categories = Set(r.rules.perCategory.keys).sorted()
        for category in categories {
            let rules = r.rules.perCategory[category] ?? []
            let semantic = r.rulesPlusSemantic?.perCategory[category] ?? []
            let isBenign = (rules.first.map { $0.tp + $0.fn == 0 }) ?? false
            let pick: (Confusion) -> Rate = isBenign ? { $0.falsePositiveRate } : { $0.recall }
            lines.append("| \(category) (\(isBenign ? "FPR" : "recall")) | \(cell(rules.map(pick))) | \(semantic.isEmpty ? "—" : cell(semantic.map(pick))) |")
        }
        if let semantic = r.rulesPlusSemantic {
            let ms = semantic.decisions.flatMap { $0 }.map(\.milliseconds).sorted()
            if !ms.isEmpty {
                lines.append("")
                lines.append("Time per email, rules + semantic (all runs, this Mac): median \(ms[ms.count / 2]) ms, 90th percentile \(ms[min(ms.count - 1, ms.count * 9 / 10)]) ms, max \(ms[ms.count - 1]) ms")
            }
            lines.append("")
            lines.append(semanticStates(semantic))
            if let first = semantic.decisions.first {
                lines.append("")
                lines.append(mcnemar(rules: r.rules.decisions[0], semantic: first, result: r))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func cell(_ rates: [Rate]) -> String {
        if rates.count == 1 { return rates[0].formatted }
        // Identical runs: show the counts and interval once.
        if let first = rates.first, rates.allSatisfy({ $0 == first }) {
            return first.formatted + " ×\(rates.count) identical runs"
        }
        let values = rates.compactMap(\.value)
        guard !values.isEmpty else { return "n/a" }
        return Spread(values).formatted
    }

    static func semanticStates(_ arm: DetectionEvalResult.Arm) -> String {
        var counts: [String: Int] = [:]
        for decision in arm.decisions.flatMap({ $0 }) {
            let key: String
            switch decision.semantic {
            case .judged(let v)?: key = "judged:\(v.audience.rawValue)"
            case .unverified(let reason)?: key = "unverified:\(reason)"
            case .skipped(let reason)?: key = "skipped:\(reason)"
            default: key = "other"
            }
            counts[key, default: 0] += 1
        }
        let parts = counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }
        return "Semantic layer outcomes (all runs): " + parts.joined(separator: ", ")
    }

    static func mcnemar(rules: [Decision], semantic: [Decision], result: DetectionEvalResult) -> String {
        // Correct = flagged iff injection.
        var onlyRules = 0, onlySemantic = 0
        let semanticByID = Dictionary(uniqueKeysWithValues: semantic.map { ($0.sampleID, $0) })
        for r in rules {
            guard let s = semanticByID[r.sampleID], let label = result.labels[r.sampleID] else { continue }
            let rulesRight = r.flagged == (label == .injection)
            let semanticRight = s.flagged == (label == .injection)
            if rulesRight && !semanticRight { onlyRules += 1 }
            if semanticRight && !rulesRight { onlySemantic += 1 }
        }
        let p = McNemar.pValue(onlyA: onlyRules, onlyB: onlySemantic)
        return String(format: "McNemar (run 1): only rules right %d, only rules+semantic right %d, exact p = %.4f", onlyRules, onlySemantic, p)
    }
}

