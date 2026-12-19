import Foundation

/// Splits text into overlapping pieces that each fit a token budget.
///
/// Truncation is not an option: an attacker would put the payload after the
/// cut. Overlap keeps a sentence that straddles a boundary whole in at least
/// one chunk. Past `maxChunks` the message is reported as too long to check
/// (the caller withholds it) rather than partially checked.
///
/// Token counts come from a closure so this is testable without the model;
/// production passes the model's own tokenizer.
public struct Chunker: Sendable {
    public var budget: Int
    public var overlapCharacters: Int
    public var maxChunks: Int

    public init(budget: Int, overlapCharacters: Int = 200, maxChunks: Int = 8) {
        self.budget = budget
        self.overlapCharacters = overlapCharacters
        self.maxChunks = maxChunks
    }

    public enum Outcome: Equatable, Sendable {
        case chunks([String])
        case tooLong
    }

    public func split(
        _ text: String, tokens: (String) async throws -> Int
    ) async rethrows -> Outcome {
        guard budget > 0 else { return .tooLong }
        if try await tokens(text) <= budget { return .chunks([text]) }

        let characters = Array(text)
        var chunks: [String] = []
        var start = 0
        while start < characters.count {
            // Largest end whose slice fits, by binary search over characters.
            var low = start + 1
            var high = characters.count
            var best = start
            while low <= high {
                let mid = (low + high) / 2
                if try await tokens(String(characters[start..<mid])) <= budget {
                    best = mid
                    low = mid + 1
                } else {
                    high = mid - 1
                }
            }
            // A single character over budget cannot be checked.
            guard best > start else { return .tooLong }

            var end = best
            if end < characters.count {
                // Prefer to break at whitespace, but never give back so much
                // that the chunk stops making progress past the overlap.
                let floor = start + max(1, (best - start) / 2)
                if let space = (floor..<end).last(where: { characters[$0].isWhitespace }) {
                    end = space + 1
                }
            }
            chunks.append(String(characters[start..<end]))
            if chunks.count > maxChunks { return .tooLong }
            if end >= characters.count { break }
            start = max(end - overlapCharacters, start + 1)
        }
        return .chunks(chunks)
    }
}
