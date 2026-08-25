import Foundation
import GatepostCore

/// What the imapd helper reports for the settings screen, in one atomic JSON
/// file — the same app-visible channel shape as `MirrorState.lastError`.
public struct LocalServerState: Codable, Sendable, Equatable {
    public var port: Int
    public var startedAt: Date?
    public var pid: Int?
    public var lastError: String?

    public init(port: Int, startedAt: Date? = nil, pid: Int? = nil, lastError: String? = nil) {
        self.port = port
        self.startedAt = startedAt
        self.pid = pid
        self.lastError = lastError
    }
}

public struct LocalServerStateStore: Sendable {
    public let fileURL: URL

    public init(directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.fileURL = directory.appendingPathComponent("imapd-state.json")
    }

    public static func appGroup() -> LocalServerStateStore? {
        AppGroup.gatewayDirectory.map(LocalServerStateStore.init(directory:))
    }

    public func load() -> LocalServerState? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(LocalServerState.self, from: data)
    }

    public func save(_ state: LocalServerState) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(state).write(to: fileURL, options: .atomic)
    }
}
