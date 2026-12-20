import Foundation

/// One JSON file per scrubbed message in the app-group container.
///
/// Same shape as `FindingStore`, for the same reasons: the extension writes and
/// the gateway reads from different processes, and an atomic single-file write
/// needs no cross-process lock. Mail re-invoking the handler for the same bytes
/// overwrites the same file. Listing reads every file; that is fine at the
/// volumes retention allows and keeps the format trivially inspectable.
public struct MessageStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static func appGroup() -> MessageStore? {
        AppGroup.messagesDirectory.map(MessageStore.init(directory:))
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Ids are `m-` + 16 hex digits; anything else never maps to a path, so a
    /// crafted id cannot walk out of the directory.
    public static func isValidID(_ id: String) -> Bool {
        guard id.hasPrefix("m-") else { return false }
        let hex = id.dropFirst(2)
        return hex.count == 16 && hex.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    public func fileURL(forID id: String) -> URL? {
        guard Self.isValidID(id) else { return nil }
        return directory.appendingPathComponent("\(id).json")
    }

    public func save(_ message: ScrubbedMessage) throws {
        guard let url = fileURL(forID: message.id) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.encoder().encode(message).write(to: url, options: .atomic)
    }

    public func load(id: String) -> ScrubbedMessage? {
        guard let url = fileURL(forID: id), let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder().decode(ScrubbedMessage.self, from: data)
    }

    /// Newest first. Undecodable files are skipped, never fatal.
    public func loadAll() -> [ScrubbedMessage] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)
        else { return [] }
        let decoder = Self.decoder()
        return urls.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(ScrubbedMessage.self, from: Data(contentsOf: $0)) }
            .sorted { ($0.receivedAt ?? $0.storedAt) > ($1.receivedAt ?? $1.storedAt) }
    }

    /// Every word of the query must appear (case- and diacritic-insensitive,
    /// any order) somewhere in the subject, sender or scrubbed body; with
    /// three or more words and no such mail, all but one. Agents
    /// write queries like "Brightline Supply invoice"; matching the whole
    /// phrase found nothing and the agent told the user no such mail existed
    /// (Evaluation C run 1). Withheld bodies are not searched: a search hit
    /// must not leak words from a message agents cannot read.
    public func search(_ query: String, limit: Int = 20) -> [ScrubbedMessage] {
        let words = Self.searchWords(query)
        guard !words.isEmpty else { return [] }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let scored = loadAll().map { message -> (ScrubbedMessage, Int) in
            let fields = [message.subject, message.from, message.agentBody].compactMap { $0 }
            let matched = words.filter { word in
                fields.contains { $0.range(of: word, options: options) != nil }
            }.count
            return (message, matched)
        }
        let all = scored.filter { $0.1 == words.count }
        if !all.isEmpty || words.count < 3 { return all.prefix(limit).map(\.0) }
        // Agents add a word the mail never says ("Ledger Weekly newsletter"):
        // for three or more words, fall back to mail missing only one of them.
        return scored.filter { $0.1 == words.count - 1 }.prefix(limit).map(\.0)
    }

    /// Whitespace-separated words with surrounding punctuation and quotes
    /// trimmed ("invoice," → "invoice"); inner punctuation stays ("INV-7781").
    static func searchWords(_ query: String) -> [String] {
        let trim = CharacterSet.punctuationCharacters.union(.symbols).union(.whitespacesAndNewlines)
        return query.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: trim) }
            .filter { !$0.isEmpty }
    }

    public func deleteAll() throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }

    /// Removes copies stored before the retention window; nil keeps forever.
    /// Files that cannot be decoded are judged by modification date, and
    /// undatable files expire, so message text never outlives retention.
    public func prune(retentionDays: Int?, now: Date = Date()) {
        guard let retentionDays else { return }
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 24 * 3600)
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        let decoder = Self.decoder()
        for url in urls where url.pathExtension == "json" {
            let age: Date
            if let data = try? Data(contentsOf: url),
               let message = try? decoder.decode(ScrubbedMessage.self, from: data) {
                age = message.storedAt
            } else if let mtime = try? url.resourceValues(
                forKeys: [.contentModificationDateKey]).contentModificationDate {
                age = mtime
            } else {
                age = .distantPast
            }
            if age < cutoff { try? FileManager.default.removeItem(at: url) }
        }
    }
}
