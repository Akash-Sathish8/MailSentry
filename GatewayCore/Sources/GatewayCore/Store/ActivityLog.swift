import Foundation
import GatepostCore

public struct ActivityEntry: Codable, Sendable, Equatable {
    public var timestamp: Date
    public var tool: String
    /// Envelope-level argument summary — never message bodies (the v1
    /// persistence rules apply to gateway state too).
    public var argsSummary: String
    public var verdictTier: String?
    public var durationMs: Int
    public var outcome: String

    public init(
        timestamp: Date = Date(), tool: String, argsSummary: String,
        verdictTier: String? = nil, durationMs: Int, outcome: String
    ) {
        self.timestamp = timestamp
        self.tool = tool
        self.argsSummary = argsSummary
        self.verdictTier = verdictTier
        self.durationMs = durationMs
        self.outcome = outcome
    }
}

/// Append-only JSONL log of every gateway tool call, readable by the
/// companion app's activity view. Rotates at 1 MB like DiagnosticLog.
public actor ActivityLog {
    public static let maxBytes = 1024 * 1024

    private let fileURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(directory: URL, fileName: String = "activity.log") {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.fileURL = directory.appendingPathComponent(fileName)
        self.encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        self.decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
    }

    public static func appGroup() -> ActivityLog? {
        AppGroup.gatewayDirectory.map { ActivityLog(directory: $0) }
    }

    /// The mirror runs in its own process; ActivityLog is single-process, so
    /// the mirror writes its own file rather than sharing the gateway's.
    public static func mirrorAppGroup() -> ActivityLog? {
        AppGroup.gatewayDirectory.map { ActivityLog(directory: $0, fileName: "mirror-activity.log") }
    }

    public func append(_ entry: ActivityEntry) {
        guard var line = try? encoder.encode(entry) else { return }
        line.append(0x0A)
        rotateIfNeeded()
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }

    /// Most recent entries, newest first. Corrupt lines are skipped.
    public func tail(maxEntries: Int = 200) -> [ActivityEntry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return data.split(separator: 0x0A).suffix(maxEntries)
            .compactMap { try? decoder.decode(ActivityEntry.self, from: Data($0)) }
            .reversed()
    }

    private func rotateIfNeeded() {
        guard let size = try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int,
              size > Self.maxBytes
        else { return }
        let backup = fileURL.deletingPathExtension().appendingPathExtension("log.1")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: fileURL, to: backup)
    }
}
