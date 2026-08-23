import Foundation

/// Tiny seeded PRNG for reproducible fuzzing. SplitMix64 is deterministic and
/// dependency-free — the same seed always yields the same mutation stream, so a
/// failure prints a seed the developer can replay exactly. `Math.random`-style
/// entropy would make failures un-reproducible.
struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) { self.state = seed }

    mutating func next() -> UInt64 {
        state = state &+ 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    /// Uniform in `0..<upperBound` (upperBound > 0).
    mutating func int(below upperBound: Int) -> Int {
        precondition(upperBound > 0)
        return Int(next() % UInt64(upperBound))
    }

    /// FNV-1a over a string — used to derive a per-fixture seed so that adding
    /// or removing fixtures never shifts any other fixture's mutation stream.
    static func hash(_ string: String) -> UInt64 {
        var h: UInt64 = 0xCBF29CE484222325
        for byte in string.utf8 {
            h ^= UInt64(byte)
            h = h &* 0x100000001B3
        }
        return h
    }
}
