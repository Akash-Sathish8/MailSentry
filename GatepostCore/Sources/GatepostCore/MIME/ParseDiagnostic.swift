import Foundation

/// A structured, non-fatal problem encountered while parsing a message.
///
/// The parser never throws and never crashes on malformed input; instead it
/// returns a partial tree alongside a list of these. `code` is a stable,
/// machine-matchable identifier (e.g. `"missing-end-boundary"`) so fixtures can
/// assert on failure modes without depending on human-readable wording.
public struct ParseDiagnostic: Codable, Equatable, Sendable {
    public enum Severity: String, Codable, Sendable {
        case warning
        case error
    }

    public var severity: Severity
    public var code: String
    public var detail: String

    public init(severity: Severity, code: String, detail: String) {
        self.severity = severity
        self.code = code
        self.detail = detail
    }
}
