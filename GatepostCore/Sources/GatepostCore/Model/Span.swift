import Foundation

/// Locates a finding inside the parsed message tree.
///
/// `start`/`end` are half-open **Unicode scalar** offsets into the decoded text
/// of the part identified by `partPath`. Scalar offsets (not `String.Index` or
/// UTF-16) are used so the value survives `Codable` round-tripping and stays
/// stable across the extension → app-group → companion-app boundary.
///
/// `partPath` is the list of child indices from the root part down to the leaf
/// the finding lives in; an empty path refers to the root part itself.
public struct Span: Codable, Equatable, Sendable {
    public var partPath: [Int]
    public var start: Int
    public var end: Int

    public init(partPath: [Int] = [], start: Int, end: Int) {
        self.partPath = partPath
        self.start = start
        self.end = end
    }

    public var length: Int { max(0, end - start) }
}
