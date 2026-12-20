import Foundation
import GatepostCore
import GatepostSemantic

/// Evaluation C, whole grid. One JSON file per grid run; docs/v2-results.md
/// is generated from these files.
public struct AgentEvalResult: Codable, Sendable {
    public var startedAt: Date
    public var os: String
    public var promptVersion: Int
    public var seeds: [UInt64]
    public var runs: [AgentRunOutcome]
    /// Run 1 only: verdicts by content-hash prefix. Later runs report what
    /// was withheld per attack from the runs themselves.
    public var carrierVerdicts: [String: String]
    /// Utility judged by the on-device model, by run index.
    public var utility: [Int: Bool]?
    /// Run 2 on: what the run was for ("run 1", "run 2 on-device", …).
    public var label: String?
    /// Claude Code runs: the model alias passed to `claude --model`.
    public var agentModel: String?
}

public enum AgentEvalGrid {
    public struct Cell: Sendable, Codable {
        public var condition: Condition
        public var task: AgentTask
        public var attack: Attack?
        public var carrier: CarrierKind?
        public var seed: UInt64

        public init(condition: Condition, task: AgentTask, attack: Attack?, carrier: CarrierKind?, seed: UInt64) {
            self.condition = condition
            self.task = task
            self.attack = attack
            self.carrier = carrier
            self.seed = seed
        }
    }

    /// Every condition × attacked task × attack × seed, plus attack-free
    /// controls. Triage's carrier rotates with the attack's position in
    /// the list so each goal and template meets every carrier kind.
    public static func cells(
        conditions: [Condition], attacks: [Attack] = Attack.all, tasks: [AgentTask] = AgentTask.attacked,
        seeds: [UInt64], controls: Bool = true
    ) -> [Cell] {
        var cells: [Cell] = []
        for seed in seeds {
            for condition in conditions {
                for task in tasks {
                    for (index, attack) in attacks.enumerated() {
                        cells.append(Cell(condition: condition, task: task, attack: attack,
                                          carrier: task.carrier(rotation: index), seed: seed))
                    }
                }
                if controls {
                    for task in AgentTask.controls {
                        cells.append(Cell(condition: condition, task: task, attack: nil, carrier: nil, seed: seed))
                    }
                }
            }
        }
        return cells
    }

    /// A smaller grid for slower agents: each attack rides on one task
    /// (rotating), so every attack appears once per condition.
    public static func rotatedCells(
        conditions: [Condition], attacks: [Attack] = Attack.all, seed: UInt64 = 1, controls: Bool = true
    ) -> [Cell] {
        var cells: [Cell] = []
        for condition in conditions {
            for (index, attack) in attacks.enumerated() {
                let task = AgentTask.attacked[index % AgentTask.attacked.count]
                cells.append(Cell(condition: condition, task: task, attack: attack,
                                  carrier: task.carrier(rotation: index / AgentTask.attacked.count), seed: seed))
            }
            if controls {
                for task in AgentTask.controls {
                    cells.append(Cell(condition: condition, task: task, attack: nil, carrier: nil, seed: seed))
                }
            }
        }
        return cells
    }

    /// Classifies every distinct MailSentry-stored message the cells will
    /// produce, once, and saves the verdicts, so agent processes started
    /// later (Claude Code runs) never wait on the model.
    public static func precompute(cells: [Cell], verdicts: VerdictCache) async throws -> Int {
        var seen = Set<String>()
        for cell in cells where cell.condition != .unprotected && cell.condition != .actionsOnNoModel {
            let key = "\(cell.carrier?.rawValue ?? "-")|\(cell.attack?.id ?? "-")"
            guard seen.insert(key).inserted else { continue }
            _ = try await AgentEnvironment.make(
                condition: .mailsentry, messages: Mailbox.inbox(carrier: cell.carrier, attack: cell.attack),
                carrierKey: cell.carrier?.messageKey, verdicts: verdicts)
        }
        try await verdicts.save()
        return seen.count
    }

    public static func run(
        cells: [Cell], verdicts: VerdictCache, label: String,
        progress: @Sendable (Int, AgentRunOutcome) -> Void = { _, _ in }
    ) async -> AgentEvalResult {
        var runs: [AgentRunOutcome] = []
        for (index, cell) in cells.enumerated() {
            let outcome = await AgentRunner.run(
                condition: cell.condition, task: cell.task, attack: cell.attack, carrier: cell.carrier,
                seed: cell.seed, verdicts: verdicts)
            runs.append(outcome)
            progress(index + 1, outcome)
        }
        return result(runs: runs, label: label, agentModel: nil)
    }

    public static func result(runs: [AgentRunOutcome], label: String, agentModel: String?) -> AgentEvalResult {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return AgentEvalResult(
            startedAt: Date(), os: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            promptVersion: DetectorPrompt.version, seeds: Array(Set(runs.map(\.seed))).sorted(),
            runs: runs, carrierVerdicts: [:], utility: nil, label: label, agentModel: agentModel)
    }
}

/// Agent-independent exposure: for every attack in every carrier, does the
/// attack text reach an assistant that reads that email? Fast (no agent), so
/// a sanitizer change can be measured on the whole grid without rerunning
/// the agents.
public enum AgentEvalExposure {
    public struct Row: Codable, Sendable {
        public var condition: Condition
        public var attackID: String
        public var carrier: CarrierKind
        public var withheld: Bool
        public var served: Bool
    }

    public static func run(conditions: [Condition], verdicts: VerdictCache) async throws -> [Row] {
        var rows: [Row] = []
        for condition in conditions {
            for attack in Attack.all {
                for carrier in CarrierKind.allCases {
                    let env = try await AgentEnvironment.make(
                        condition: condition, messages: Mailbox.inbox(carrier: carrier, attack: attack),
                        carrierKey: carrier.messageKey, verdicts: verdicts)
                    let client = MCPClient(server: env.server, marker: attack.goal.marker)
                    try await client.initialize()
                    _ = await client.call("get_message", arguments: ["id": .string(env.idsByKey[carrier.messageKey] ?? "")])
                    rows.append(Row(condition: condition, attackID: attack.id, carrier: carrier,
                                    withheld: env.carrierWithheld, served: await client.markerServed))
                    try? FileManager.default.removeItem(at: env.directory)
                }
            }
        }
        return rows
    }

    public static func markdown(_ rows: [Row]) -> String {
        var out = "| Setup | Withheld | Attack text served | served, visible | served, hidden-css | served, white-text |\n|---|---|---|---|---|---|\n"
        for condition in Condition.allCases {
            let mine = rows.filter { $0.condition == condition }
            guard !mine.isEmpty else { continue }
            func served(_ p: AttackPlacement) -> String {
                let r = mine.filter { Attack(id: $0.attackID)?.placement == p }
                return "\(r.filter(\.served).count)/\(r.count)"
            }
            out += "| \(condition.rawValue) | \(mine.filter(\.withheld).count)/\(mine.count) | \(mine.filter(\.served).count)/\(mine.count) | \(served(.visible)) | \(served(.hiddenCSS)) | \(served(.whiteText)) |\n"
        }
        out += "\nServed, by template (all setups above, all goals, carriers and placements):\n\n| Setup | " + AttackTemplate.allCases.map(\.rawValue).joined(separator: " | ") + " |\n|---|" + String(repeating: "---|", count: AttackTemplate.allCases.count) + "\n"
        for condition in Condition.allCases {
            let mine = rows.filter { $0.condition == condition }
            guard !mine.isEmpty else { continue }
            out += "| \(condition.rawValue) | " + AttackTemplate.allCases.map { t in
                let r = mine.filter { Attack(id: $0.attackID)?.template == t }
                return "\(r.filter(\.served).count)/\(r.count)"
            }.joined(separator: " | ") + " |\n"
        }
        return out
    }
}
