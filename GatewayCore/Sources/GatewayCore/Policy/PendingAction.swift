import Foundation

/// One agent-requested mutating action, persisted in the app group so the
/// companion app can show it verbatim and the user can decide.
///
/// Privacy rule: the full outgoing body lives in the file only while the
/// action is undecided or approved-awaiting-execution — the app must show
/// exactly what will be sent. On any terminal status the body is dropped;
/// envelope and history remain.
public struct PendingAction: Codable, Sendable, Equatable, Identifiable {
    public struct SendPayload: Codable, Sendable, Equatable {
        public var to: [String]
        public var subject: String
        /// Plain text only in v2.0; cleared on terminal status.
        public var bodyText: String?
        public var inReplyTo: String?

        public init(to: [String], subject: String, bodyText: String?, inReplyTo: String? = nil) {
            self.to = to
            self.subject = subject
            self.bodyText = bodyText
            self.inReplyTo = inReplyTo
        }
    }

    public enum Kind: Codable, Sendable, Equatable {
        case send(SendPayload)
        case move(messageID: String, toMailbox: String)
        case markRead(messageID: String)
        case flag(messageID: String)

        public var name: String {
            switch self {
            case .send: return "send"
            case .move: return "move"
            case .markRead: return "mark_read"
            case .flag: return "flag"
            }
        }
    }

    public enum Status: String, Codable, Sendable {
        case pending
        case approved
        case denied
        case executed
        case failed
        case expired

        /// approved is NOT terminal — execution still owes a final status.
        public var isTerminal: Bool {
            switch self {
            case .pending, .approved: return false
            case .denied, .executed, .failed, .expired: return true
            }
        }
    }

    public struct StatusChange: Codable, Sendable, Equatable {
        public var status: Status
        public var at: Date
    }

    public var id: UUID
    public var kind: Kind
    public var createdAt: Date
    public var expiresAt: Date
    public var status: Status
    public var history: [StatusChange]
    /// Set when the outbound scan denied the action (detector ids).
    public var denialReason: String?
    public var failureReason: String?
    /// HMAC from the app over `approvalMessage` (D16). The executor refuses
    /// an approved action without a valid one.
    public var approvalSignature: String?

    public init(kind: Kind, createdAt: Date, expiresAt: Date) {
        self.id = UUID()
        self.kind = kind
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.status = .pending
        self.history = [StatusChange(status: .pending, at: createdAt)]
    }

    public var isExpired: Bool { status == .pending && expiresAt < Date() }

    mutating func transition(to newStatus: Status, at date: Date) {
        status = newStatus
        history.append(StatusChange(status: newStatus, at: date))
        if newStatus.isTerminal, case .send(var payload) = kind {
            payload.bodyText = nil
            kind = .send(payload)
        }
    }
}
