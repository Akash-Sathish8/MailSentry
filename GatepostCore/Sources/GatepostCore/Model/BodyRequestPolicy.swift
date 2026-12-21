import Foundation

/// Whether the extension should ask Mail for a message's body.
///
/// Mail calls the handler once before the body has downloaded; answering
/// "invoke again with body" makes Mail fetch it and call back. When Mail syncs
/// a large mailbox (first launch after an upgrade, an account re-added), it
/// calls for thousands of old messages at once. In the live check of
/// 2026-12-20, 6,690 such messages were postponed for their bodies and Mail
/// then stopped calling the extension for new mail until it was relaunched.
/// MailSentry's scope is new mail, so old messages without a body are let go.
public enum BodyRequestPolicy {
    /// Messages received longer ago than this are not new mail.
    public static let newMailWindow: TimeInterval = 7 * 24 * 60 * 60

    /// True when the message is recent enough to be worth its body. A
    /// missing date counts as recent: never skip mail because Mail did not
    /// say when it arrived.
    public static func shouldRequestBody(receivedAt: Date?, now: Date = Date()) -> Bool {
        guard let receivedAt else { return true }
        return now.timeIntervalSince(receivedAt) <= newMailWindow
    }
}
