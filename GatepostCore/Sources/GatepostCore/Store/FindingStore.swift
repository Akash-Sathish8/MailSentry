import Foundation

/// One JSON file per record in the app-group container.
///
/// File-per-record is deliberate: the extension writes and the app reads from
/// different processes, and atomic single-file writes need no cross-process
/// locking. Rescanning the same message overwrites its own record (dedupe by
/// construction), and pruning is file deletion.
public struct FindingStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static func appGroup() -> FindingStore? {
        AppGroup.findingsDirectory.map(FindingStore.init(directory:))
    }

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

    public func fileURL(for record: FindingRecord) -> URL {
        directory.appendingPathComponent("\(record.messageFingerprint.prefix(16)).json")
    }

    public func save(_ record: FindingRecord) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try Self.encoder().encode(record)
        try data.write(to: fileURL(for: record), options: .atomic)
    }

    /// Newest first. Undecodable files are skipped, never fatal — a corrupt
    /// record must not take the findings list down with it.
    public func loadAll() -> [FindingRecord] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return [] }

        var records: [FindingRecord] = []
        for url in urls where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let record = try? Self.decoder().decode(FindingRecord.self, from: data) else {
                continue
            }
            records.append(record)
        }
        return records.sorted { ($0.receivedAt ?? $0.scannedAt) > ($1.receivedAt ?? $1.scannedAt) }
    }

    public func deleteAll() throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }

    /// Removes records older than the retention window. `retentionDays` nil means
    /// keep forever.
    ///
    /// Enumerates files directly rather than only decoded records: a corrupt or
    /// future-schema file cannot be decoded, but its message-derived excerpts
    /// must still not outlive retention. Such files are judged by their
    /// filesystem modification date instead of a `scannedAt` we cannot read.
    public func prune(retentionDays: Int?, now: Date = Date()) {
        guard let retentionDays else { return }
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 24 * 3600)
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }

        let decoder = Self.decoder()
        for url in urls where url.pathExtension == "json" {
            let age: Date
            if let data = try? Data(contentsOf: url),
               let record = try? decoder.decode(FindingRecord.self, from: data) {
                age = record.scannedAt
            } else if let mtime = try? url.resourceValues(
                forKeys: [.contentModificationDateKey]).contentModificationDate {
                age = mtime
            } else {
                // No timestamp available at all: treat as expired rather than
                // immortal, so undatable junk cannot accumulate forever.
                age = .distantPast
            }
            if age < cutoff {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
