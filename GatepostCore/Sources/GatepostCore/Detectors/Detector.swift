import Foundation

/// Common interface for every detector.
///
/// A detector is a pure function from a parsed message to zero or more findings.
/// It reaches into the parts it cares about (text leaves, HTML leaves, headers)
/// and reports what it sees; it makes no decision about Mail actions — that is
/// derived centrally in `Verdict`. Detectors are `Sendable` so the scan pipeline
/// can run them without shared mutable state.
///
/// Confidence lives on each `Finding`, not here: the spec grades some detectors
/// per occurrence (hidden-CSS is high only when the hidden text is substantive).
public protocol Detector: Sendable {
    /// Stable identifier used in `Finding.detectorID`, fixtures, and UI, e.g.
    /// `"zero-width"`.
    static var identifier: String { get }

    /// Inspects the message and returns any findings. Must never throw; a
    /// detector that cannot analyze a part simply returns nothing for it.
    func scan(_ message: ParsedMessage) -> [Finding]
}
