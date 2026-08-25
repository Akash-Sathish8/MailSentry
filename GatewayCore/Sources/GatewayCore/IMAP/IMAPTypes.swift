import Foundation

public struct Mailbox: Sendable, Equatable {
    public var name: String
    public var attributes: [String]
    public var delimiter: String?

    public init(name: String, attributes: [String] = [], delimiter: String? = nil) {
        self.name = name
        self.attributes = attributes
        self.delimiter = delimiter
    }

    /// \Noselect mailboxes are hierarchy placeholders, not fetchable.
    public var isSelectable: Bool {
        !attributes.contains { $0.caseInsensitiveCompare("\\Noselect") == .orderedSame }
    }
}

public struct SelectedMailbox: Sendable, Equatable {
    public var name: String
    /// Part of the stable cross-session message id (`mailbox/UIDVALIDITY:UID`);
    /// a change invalidates every id previously handed to an agent.
    public var uidValidity: Int?
    public var exists: Int?
    /// Next UID the server will assign — the mirror's watermark baseline at
    /// enablement and after a UIDVALIDITY reset.
    public var uidNext: Int?

    public init(name: String, uidValidity: Int? = nil, exists: Int? = nil, uidNext: Int? = nil) {
        self.name = name
        self.uidValidity = uidValidity
        self.exists = exists
        self.uidNext = uidNext
    }
}

/// Outcome of an APPEND; uid fields present only when the server offers
/// UIDPLUS ([APPENDUID ...]).
public struct AppendResult: Sendable, Equatable {
    public var uidValidity: Int?
    public var uid: Int?

    public init(uidValidity: Int? = nil, uid: Int? = nil) {
        self.uidValidity = uidValidity
        self.uid = uid
    }
}

public struct IMAPAddress: Sendable, Equatable {
    public var name: String?
    public var mailbox: String?
    public var host: String?

    public init(name: String? = nil, mailbox: String? = nil, host: String? = nil) {
        self.name = name
        self.mailbox = mailbox
        self.host = host
    }

    public var email: String? {
        guard let mailbox, let host else { return nil }
        return "\(mailbox)@\(host)"
    }
}

/// Raw envelope fields as the server sent them. RFC 2047 decoding is a
/// presentation concern handled above this layer.
public struct IMAPEnvelope: Sendable, Equatable {
    public var date: String?
    public var subject: String?
    public var from: [IMAPAddress]
    public var to: [IMAPAddress]
    /// Kept for address attribution (the private-alias channel matches
    /// To/Cc/Delivered-To). Bcc stays dropped — never used for attribution.
    public var cc: [IMAPAddress]
    public var inReplyTo: String?
    public var messageID: String?

    public init(
        date: String? = nil, subject: String? = nil, from: [IMAPAddress] = [],
        to: [IMAPAddress] = [], cc: [IMAPAddress] = [], inReplyTo: String? = nil,
        messageID: String? = nil
    ) {
        self.date = date
        self.subject = subject
        self.from = from
        self.to = to
        self.cc = cc
        self.inReplyTo = inReplyTo
        self.messageID = messageID
    }
}

public struct MessageSummary: Sendable, Equatable {
    public var uid: Int
    public var flags: [String]
    public var size: Int?
    public var envelope: IMAPEnvelope?
    /// Server arrival timestamp, verbatim; the mirror passes it to APPEND
    /// after validation so copies keep their arrival order.
    public var internalDate: String?
    /// Raw Delivered-To header values, fetched alongside the envelope — the
    /// most reliable attribution signal (it names the actual delivery
    /// address, which To/Cc need not contain).
    public var deliveredTo: [String]
    /// The message already carries X-MailSentry-Mirrored — the mirror's loop
    /// guard, checked before any body fetch.
    public var hasMirrorHeader: Bool

    public init(
        uid: Int, flags: [String] = [], size: Int? = nil, envelope: IMAPEnvelope? = nil,
        internalDate: String? = nil, deliveredTo: [String] = [], hasMirrorHeader: Bool = false
    ) {
        self.uid = uid
        self.flags = flags
        self.size = size
        self.envelope = envelope
        self.internalDate = internalDate
        self.deliveredTo = deliveredTo
        self.hasMirrorHeader = hasMirrorHeader
    }
}

public struct IMAPError: Error, Sendable, CustomStringConvertible {
    public enum Kind: Sendable, Equatable {
        case connectionClosed
        case commandFailed
        case parseError
        case tooLarge
        case timeout
        case notFound
    }

    public var kind: Kind
    public var message: String
    /// Human text from the server's NO/BAD, kept verbatim for diagnostics.
    public var serverText: String?

    public init(kind: Kind, message: String, serverText: String? = nil) {
        self.kind = kind
        self.message = message
        self.serverText = serverText
    }

    public var description: String {
        serverText.map { "\(message) (server: \($0))" } ?? message
    }
}
