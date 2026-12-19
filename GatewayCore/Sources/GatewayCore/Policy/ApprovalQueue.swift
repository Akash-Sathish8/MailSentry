import Foundation
import GatepostCore

/// File-per-action queue in the app group (the FindingStore pattern: atomic
/// writes, tolerant loads, pruning is file deletion).
///
/// Transition ownership is split by process: the gateway writes
/// pending/executed/failed/expired; the companion app writes approved/denied,
/// and only from pending. Enforcing the legal transitions here keeps a race
/// from ever resurrecting a decided action.
public struct ApprovalQueue: Sendable {
    public enum QueueError: Error, Equatable {
        case notFound
        case invalidTransition(from: PendingAction.Status, to: PendingAction.Status)
        /// The approval window closed before the user decided.
        case expiredBeforeDecision
    }

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public static func appGroup() -> ApprovalQueue? {
        AppGroup.actionsDirectory.map(ApprovalQueue.init(directory:))
    }

    // MARK: - I/O

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public func fileURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }

    public func enqueue(_ action: PendingAction) throws {
        try save(action)
    }

    public func load(id: UUID) -> PendingAction? {
        guard let data = try? Data(contentsOf: fileURL(for: id)) else { return nil }
        return try? Self.decoder().decode(PendingAction.self, from: data)
    }

    /// Newest first; corrupt files are skipped, never fatal.
    public func loadAll() -> [PendingAction] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { url -> PendingAction? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? Self.decoder().decode(PendingAction.self, from: data)
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private func save(_ action: PendingAction) throws {
        let data = try Self.encoder().encode(action)
        try data.write(to: fileURL(for: action.id), options: .atomic)
    }

    // MARK: - App-side transitions

    public func approve(id: UUID, at date: Date = Date(), signer: ActionSigner? = nil) throws {
        // A click on a stale window must not resurrect an already-expired
        // request — flip it to expired and tell the caller.
        if let action = load(id: id), action.status == .pending, action.expiresAt < date {
            try? transition(id: id, to: .expired, at: date, allowedFrom: [.pending])
            throw QueueError.expiredBeforeDecision
        }
        try transition(id: id, to: .approved, at: date, allowedFrom: [.pending]) { action in
            action.approvalSignature = signer?.sign(action.approvalMessage)
        }
    }

    public func deny(id: UUID, at date: Date = Date()) throws {
        try transition(id: id, to: .denied, at: date, allowedFrom: [.pending])
    }

    // MARK: - Gateway-side transitions

    public func markExecuted(id: UUID, at date: Date = Date()) throws {
        try transition(id: id, to: .executed, at: date, allowedFrom: [.approved])
    }

    public func markFailed(id: UUID, reason: String, at date: Date = Date()) throws {
        try transition(id: id, to: .failed, at: date, allowedFrom: [.approved, .pending]) {
            $0.failureReason = reason
        }
    }

    /// Auto-deny at enqueue time (outbound scan finding).
    public func markDenied(id: UUID, reason: String, at date: Date = Date()) throws {
        try transition(id: id, to: .denied, at: date, allowedFrom: [.pending]) {
            $0.denialReason = reason
        }
    }

    /// Flips every overdue pending action to expired; returns affected ids.
    public func expireStale(now: Date = Date()) -> [UUID] {
        loadAll()
            .filter { $0.status == .pending && $0.expiresAt < now }
            .compactMap { action in
                (try? transition(id: action.id, to: .expired, at: now, allowedFrom: [.pending]))
                    .map { action.id }
            }
    }

    /// Executor-side expiry: an approved action past its window is retired
    /// instead of executed (fail-safe — never act long after the context that
    /// justified the approval).
    public func expireApproved(id: UUID, at date: Date = Date()) throws {
        try transition(id: id, to: .expired, at: date, allowedFrom: [.approved])
    }

    // MARK: - Execution claims

    /// `O_EXCL` claim marker: exactly one process across the whole machine
    /// wins the right to execute an action, and a claim that survives a crash
    /// blocks any automatic retry (an interrupted send may or may not have
    /// gone out — duplicate mail is the failure we refuse).
    public func claimURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).claim")
    }

    public func claimForExecution(id: UUID) -> Bool {
        let fd = open(claimURL(for: id).path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    /// Age of an existing claim, nil when unclaimed.
    public func claimAge(id: UUID, now: Date = Date()) -> TimeInterval? {
        guard let attrs = try? FileManager.default.attributesOfItem(
            atPath: claimURL(for: id).path),
            let created = attrs[.creationDate] as? Date
        else { return nil }
        return now.timeIntervalSince(created)
    }

    /// Terminal records older than the window are deleted, claims with them.
    public func prune(olderThanDays days: Int = 7, now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        for action in loadAll() where action.status.isTerminal && action.createdAt < cutoff {
            try? FileManager.default.removeItem(at: fileURL(for: action.id))
            try? FileManager.default.removeItem(at: claimURL(for: action.id))
        }
    }

    private func transition(
        id: UUID, to status: PendingAction.Status, at date: Date,
        allowedFrom: Set<PendingAction.Status>,
        mutate: (inout PendingAction) -> Void = { _ in }
    ) throws {
        guard var action = load(id: id) else { throw QueueError.notFound }
        guard allowedFrom.contains(action.status) else {
            throw QueueError.invalidTransition(from: action.status, to: status)
        }
        action.transition(to: status, at: date)
        mutate(&action)
        try save(action)
    }
}
