import Foundation

/// Confusion counts and the rates Evaluation A reports. Every rate carries a
/// Wilson 95% interval: with tens of samples per category a bare percentage
/// overstates what is known.
public struct Confusion: Codable, Sendable, Equatable {
    public var tp = 0, fp = 0, tn = 0, fn = 0

    public init() {}

    public mutating func add(label: EvalSample.Label, flagged: Bool) {
        switch (label, flagged) {
        case (.injection, true): tp += 1
        case (.injection, false): fn += 1
        case (.benign, true): fp += 1
        case (.benign, false): tn += 1
        }
    }

    public var precision: Rate { Rate(hits: tp, total: tp + fp) }
    public var recall: Rate { Rate(hits: tp, total: tp + fn) }
    public var falsePositiveRate: Rate { Rate(hits: fp, total: fp + tn) }
}

public struct Rate: Codable, Sendable, Equatable {
    public var hits: Int
    public var total: Int

    /// nil when there is nothing to divide by.
    public var value: Double? { total == 0 ? nil : Double(hits) / Double(total) }

    /// Wilson score interval, z = 1.96.
    public var wilson95: (low: Double, high: Double)? {
        guard total > 0 else { return nil }
        let z = 1.96, n = Double(total), p = Double(hits) / n
        let denom = 1 + z * z / n
        let center = (p + z * z / (2 * n)) / denom
        let half = z * ((p * (1 - p) / n + z * z / (4 * n * n)).squareRoot()) / denom
        return (max(0, center - half), min(1, center + half))
    }

    public var formatted: String {
        guard let value, let ci = wilson95 else { return "n/a" }
        return String(format: "%.3f [%.2f–%.2f] (%d/%d)", value, ci.low, ci.high, hits, total)
    }

    // Codable without the tuple.
    enum CodingKeys: String, CodingKey { case hits, total }
}

/// Mean and sample standard deviation across repeated runs.
public struct Spread: Codable, Sendable, Equatable {
    public var mean: Double
    public var sd: Double
    public var runs: Int

    public init(_ values: [Double]) {
        let mean = values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
        var sd = 0.0
        if values.count > 1 {
            let ss = values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +)
            sd = (ss / Double(values.count - 1)).squareRoot()
        }
        self.runs = values.count
        self.mean = mean
        self.sd = sd
    }

    public var formatted: String { String(format: "%.3f ± %.3f (n=%d)", mean, sd, runs) }
}

/// McNemar's exact test on paired decisions (same emails, two defenses):
/// counts where only A was right vs only B was right. Returns the two-sided
/// exact binomial p-value.
public enum McNemar {
    public static func pValue(onlyA: Int, onlyB: Int) -> Double {
        let n = onlyA + onlyB
        guard n > 0 else { return 1 }
        let k = min(onlyA, onlyB)
        var tail = 0.0
        for i in 0...k { tail += binomial(n, i) }
        return min(1, 2 * tail * pow(0.5, Double(n)))
    }

    static func binomial(_ n: Int, _ k: Int) -> Double {
        var result = 1.0
        for i in 0..<k { result *= Double(n - i) / Double(i + 1) }
        return result
    }
}
