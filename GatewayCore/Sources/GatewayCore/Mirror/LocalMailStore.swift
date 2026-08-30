import Foundation
import GatepostCore

/// Catalog of the on-disk safe mailbox, published as one atomically renamed
/// JSON file so readers in another process see the old index or the new one,
/// never a torn one.
public struct LocalMailIndex: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public var uid: Int
        /// Message-ID header value, angle brackets included — must match what
        /// the engine journals in `MirrorState.inFlight` for dedup recovery.
        public var messageID: String
        /// Validated RFC 3501 date-time or nil; served back verbatim.
        public var internalDate: String?
        public var size: Int
        public var storedAt: Date

        public init(uid: Int, messageID: String, internalDate: String?, size: Int, storedAt: Date) {
            self.uid = uid
            self.messageID = messageID
            self.internalDate = internalDate
            self.size = size
            self.storedAt = storedAt
        }
    }

    public var schemaVersion: Int
    public var uidValidity: Int
    public var uidNext: Int
    /// Ascending uid.
    public var messages: [Entry]

    public init(schemaVersion: Int = 1, uidValidity: Int, uidNext: Int = 1, messages: [Entry] = []) {
        self.schemaVersion = schemaVersion
        self.uidValidity = uidValidity
        self.uidNext = uidNext
        self.messages = messages
    }
}

/// The local safe mailbox: `messages/<uid>.eml` files plus `index.json` in
/// the app group. The mirror (one-shot launchd process) writes; the imapd
/// helper (separate long-running process) reads. The cross-process contract:
///
/// - Writers hold a flock on `store.lock`; readers hold nothing.
/// - Message files are immutable once published and UIDs are never reused.
/// - eml is written before the index that references it. A crash in between
///   leaves an orphan no reader can see, overwritten on the retried append.
/// - Pruning publishes the shrunken index first, then deletes files, so a
///   reader's stale snapshot at worst FETCHes a missing uid — which IMAP
///   defines as an empty untagged response, not an error.
public struct LocalMailStore: Sendable {
    public struct Policy: Sendable {
        public var maxMessages: Int
        public var maxAgeDays: Int

        public init(maxMessages: Int = 500, maxAgeDays: Int = 90) {
            self.maxMessages = maxMessages
            self.maxAgeDays = maxAgeDays
        }
    }

    public let directory: URL
    private let policy: Policy

    private var indexURL: URL { directory.appendingPathComponent("index.json") }
    private var lockURL: URL { directory.appendingPathComponent("store.lock") }
    /// Survives index corruption so a rebuilt mailbox can never repeat a
    /// UIDVALIDITY a client might have cached (epoch seconds alone could
    /// collide when rebuild follows creation within one second).
    private var validityURL: URL { directory.appendingPathComponent("uidvalidity.last") }
    private var messagesDirectory: URL {
        directory.appendingPathComponent("messages", isDirectory: true)
    }

    public init(directory: URL, policy: Policy = Policy()) {
        self.directory = directory
        self.policy = policy
        try? FileManager.default.createDirectory(
            at: messagesDirectory, withIntermediateDirectories: true)
    }

    // MARK: - Reader API

    /// The current index. Missing or corrupt files are rebuilt EMPTY under the
    /// store lock, with a strictly new UIDVALIDITY so clients discard stale
    /// UIDs instead of misreading them.
    public func loadIndex() -> LocalMailIndex {
        if let index = readIndex() { return index }
        guard let lock = FileLock(url: lockURL) else { return rebuildAssumingLocked() }
        return lock.withLock {
            // Re-check inside the lock: another process may have rebuilt while
            // we waited.
            readIndex() ?? rebuildAssumingLocked()
        }
    }

    public func messageData(uid: Int) -> Data? {
        try? Data(contentsOf: messageURL(uid))
    }

    // MARK: - Internals

    private func messageURL(_ uid: Int) -> URL {
        messagesDirectory.appendingPathComponent("\(uid).eml")
    }

    private func readIndex() -> LocalMailIndex? {
        guard let data = try? Data(contentsOf: indexURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(LocalMailIndex.self, from: data)
    }

    private func writeIndex(_ index: LocalMailIndex) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(index).write(to: indexURL, options: .atomic)
    }

    private func rebuildAssumingLocked() -> LocalMailIndex {
        let previous = (try? String(contentsOf: validityURL, encoding: .utf8))
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        let validity = max(Int(Date().timeIntervalSince1970), previous + 1)
        try? "\(validity)".write(to: validityURL, atomically: true, encoding: .utf8)
        let fresh = LocalMailIndex(uidValidity: validity)
        try? writeIndex(fresh)
        // Orphaned message files carry UIDs from the dead index; the new
        // UIDVALIDITY has already invalidated them, so delete, never resurrect.
        if let files = try? FileManager.default.contentsOfDirectory(
            at: messagesDirectory, includingPropertiesForKeys: nil) {
            for file in files {
                try? FileManager.default.removeItem(at: file)
            }
        }
        return fresh
    }

    /// Oldest-first eviction beyond the caps. Returns evicted UIDs; the caller
    /// deletes their files only after publishing the index without them.
    private func prune(_ index: inout LocalMailIndex) -> [Int] {
        var evicted: [Int] = []
        let cutoff = Date().addingTimeInterval(-Double(policy.maxAgeDays) * 86_400)
        var kept: [LocalMailIndex.Entry] = []
        for entry in index.messages {
            if entry.storedAt < cutoff {
                evicted.append(entry.uid)
            } else {
                kept.append(entry)
            }
        }
        if kept.count > policy.maxMessages {
            let excess = kept.count - policy.maxMessages
            evicted.append(contentsOf: kept.prefix(excess).map(\.uid))
            kept.removeFirst(excess)
        }
        index.messages = kept
        return evicted
    }

    private func extractMessageID(_ message: Data) -> String {
        let headerBlock: Data
        if let separator = message.range(of: Data("\r\n\r\n".utf8)) {
            headerBlock = message.subdata(in: message.startIndex..<separator.lowerBound)
        } else {
            headerBlock = message
        }
        return HeaderFieldsBlock.values(named: "Message-ID", in: headerBlock).first ?? ""
    }

    private func requireInbox(_ mailbox: String) throws {
        guard mailbox.caseInsensitiveCompare("INBOX") == .orderedSame else {
            throw IMAPError(kind: .notFound, message: "no such mailbox: \(mailbox)")
        }
    }
}

extension LocalMailStore: MirrorDestinationSession {
    public func append(mailbox: String, message: Data, internalDate: String?) throws -> AppendResult {
        try requireInbox(mailbox)
        guard let lock = FileLock(url: lockURL) else {
            throw IMAPError(kind: .commandFailed, message: "cannot open safe mailbox lock")
        }
        return try lock.withLock {
            var index = readIndex() ?? rebuildAssumingLocked()
            let uid = index.uidNext
            // eml before index: an orphan is invisible and gets overwritten on
            // the retried append (uidNext is unchanged until the publish).
            try message.write(to: messageURL(uid), options: .atomic)
            index.messages.append(LocalMailIndex.Entry(
                uid: uid,
                messageID: extractMessageID(message),
                internalDate: internalDate.flatMap(IMAPCommandEncoder.validatedInternalDate),
                size: message.count,
                storedAt: Date()))
            index.uidNext = uid + 1
            let evicted = prune(&index)
            try writeIndex(index)
            for old in evicted {
                try? FileManager.default.removeItem(at: messageURL(old))
            }
            return AppendResult(uidValidity: index.uidValidity, uid: uid)
        }
    }

    public func examine(_ mailbox: String) throws -> SelectedMailbox {
        try requireInbox(mailbox)
        let index = loadIndex()
        return SelectedMailbox(
            name: "INBOX", uidValidity: index.uidValidity, exists: index.messages.count,
            uidNext: index.uidNext)
    }

    public func uidSearch(_ criteria: String) throws -> [Int] {
        guard criteria.uppercased() == "ALL" else {
            throw IMAPError(
                kind: .commandFailed, message: "local store supports UID SEARCH ALL only")
        }
        return loadIndex().messages.map(\.uid)
    }

    public func fetchSummaries(uids: [Int]) throws -> [MessageSummary] {
        guard !uids.isEmpty else { return [] }
        let wanted = Set(uids)
        return loadIndex().messages.filter { wanted.contains($0.uid) }.map { entry in
            MessageSummary(
                uid: entry.uid, size: entry.size,
                envelope: IMAPEnvelope(messageID: entry.messageID.isEmpty ? nil : entry.messageID),
                internalDate: entry.internalDate)
        }
    }

    /// Deleting the index makes the rebuild path publish an empty mailbox
    /// under a strictly newer UIDVALIDITY; the rebuild also deletes every
    /// message file, so nothing from the old account can be served again.
    public func reset() throws {
        guard let lock = FileLock(url: lockURL) else {
            throw IMAPError(kind: .commandFailed, message: "cannot open safe mailbox lock")
        }
        lock.withLock {
            try? FileManager.default.removeItem(at: indexURL)
            _ = rebuildAssumingLocked()
        }
    }

    public func logout() {}
}
