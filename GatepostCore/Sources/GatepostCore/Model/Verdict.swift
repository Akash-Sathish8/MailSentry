import Foundation

/// What MailSentry should do about a message, kept free of MailKit/AppKit so the
/// extension can map it to an `MEMessageActionDecision` without any logic of its
/// own.
public enum RecommendedAction: String, Codable, Sendable {
    /// No indicators — take no action in Mail.
    case none
    /// Medium/experimental indicators only — background color orange, no flag.
    case markSuspicious
    /// At least one high-confidence indicator — background color red + flag.
    case markDangerous
}

/// The aggregate result of scanning one message: every finding, any parser
/// diagnostics, and the derived action.
public struct Verdict: Codable, Equatable, Sendable {
    public var findings: [Finding]
    public var diagnostics: [ParseDiagnostic]

    public init(findings: [Finding] = [], diagnostics: [ParseDiagnostic] = []) {
        self.findings = findings
        self.diagnostics = diagnostics
    }

    public var isClean: Bool { findings.isEmpty }

    public var highestConfidence: Confidence? {
        findings.map(\.confidence).max()
    }

    public var recommendedAction: RecommendedAction {
        switch highestConfidence {
        case .high:
            return .markDangerous
        case .medium, .experimental:
            return .markSuspicious
        case nil:
            return .none
        }
    }
}
