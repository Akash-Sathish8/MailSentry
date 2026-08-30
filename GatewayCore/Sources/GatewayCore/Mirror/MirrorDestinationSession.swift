import Foundation

/// The destination-facing surface of a mirror cycle. The engine only ever
/// appends built messages and reads back recent summaries for crash-recovery
/// dedup — extracting exactly those calls lets the safe mailbox live behind
/// any message store without the engine knowing which. In production that is
/// `LocalMailStore`; tests conform doubles for failure injection.
public protocol MirrorDestinationSession: Sendable {
    func append(mailbox: String, message: Data, internalDate: String?) async throws -> AppendResult
    func examine(_ mailbox: String) async throws -> SelectedMailbox
    func uidSearch(_ criteria: String) async throws -> [Int]
    func fetchSummaries(uids: [Int]) async throws -> [MessageSummary]
    /// Wipe the mailbox so nothing from a previous source account survives.
    /// Implementations must publish a strictly new UIDVALIDITY so clients
    /// discard cached UIDs instead of misreading them.
    func reset() async throws
    func logout() async
}
