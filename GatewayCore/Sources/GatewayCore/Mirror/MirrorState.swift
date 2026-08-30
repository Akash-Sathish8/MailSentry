import Foundation
import GatepostCore

/// Everything the mirror remembers between cycles, in one atomic JSON file.
/// The failure direction is duplicate-not-gap by design: `inFlight` is
/// journaled before APPEND, and the watermark advances only after APPEND OK.
public struct MirrorState: Codable, Sendable, Equatable {
    public struct InFlight: Codable, Sendable, Equatable {
        public var uid: Int
        public var messageID: String

        public init(uid: Int, messageID: String) {
            self.uid = uid
            self.messageID = messageID
        }
    }

    public var schemaVersion: Int
    /// nil until the first successful cycle establishes a baseline.
    public var uidValidity: Int?
    public var lastMirroredUID: Int?
    public var inFlight: [InFlight]
    /// LRU of recently mirrored Message-IDs, newest last — the second loop
    /// guard besides the X-MailSentry-Mirrored header.
    public var recentMessageIDs: [String]
    public var lastCycleAt: Date?
    public var lastError: String?
    public var mirroredCount: Int
    public var stubCount: Int
    /// Kept-private counts per configured alias; "other" buckets everything
    /// unattributable. Counts only — never sender or subject.
    public var privateCounts: [String: Int]
    /// "email|imaphost" of the source these copies came from. Gmail pins INBOX
    /// UIDVALIDITY to 1 across accounts, so validity alone cannot detect an
    /// account switch; nil means a build that predates the field wrote this.
    public var sourceAccount: String?

    public init(
        schemaVersion: Int = 1, uidValidity: Int? = nil, lastMirroredUID: Int? = nil,
        inFlight: [InFlight] = [], recentMessageIDs: [String] = [], lastCycleAt: Date? = nil,
        lastError: String? = nil, mirroredCount: Int = 0, stubCount: Int = 0,
        privateCounts: [String: Int] = [:], sourceAccount: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.uidValidity = uidValidity
        self.lastMirroredUID = lastMirroredUID
        self.inFlight = inFlight
        self.recentMessageIDs = recentMessageIDs
        self.lastCycleAt = lastCycleAt
        self.lastError = lastError
        self.mirroredCount = mirroredCount
        self.stubCount = stubCount
        self.privateCounts = privateCounts
        self.sourceAccount = sourceAccount
    }

    /// Tolerant decode: missing keys take their defaults so a state file from
    /// an older build never sinks the mirror.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        uidValidity = try container.decodeIfPresent(Int.self, forKey: .uidValidity)
        lastMirroredUID = try container.decodeIfPresent(Int.self, forKey: .lastMirroredUID)
        inFlight = try container.decodeIfPresent([InFlight].self, forKey: .inFlight) ?? []
        recentMessageIDs = try container.decodeIfPresent([String].self, forKey: .recentMessageIDs) ?? []
        lastCycleAt = try container.decodeIfPresent(Date.self, forKey: .lastCycleAt)
        lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
        mirroredCount = try container.decodeIfPresent(Int.self, forKey: .mirroredCount) ?? 0
        stubCount = try container.decodeIfPresent(Int.self, forKey: .stubCount) ?? 0
        privateCounts = try container.decodeIfPresent([String: Int].self, forKey: .privateCounts) ?? [:]
        sourceAccount = try container.decodeIfPresent(String.self, forKey: .sourceAccount)
    }
}

public struct MirrorStateStore: Sendable {
    public let fileURL: URL

    public init(directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.fileURL = directory.appendingPathComponent("mirror-state.json")
    }

    public static func appGroup() -> MirrorStateStore? {
        AppGroup.gatewayDirectory.map(MirrorStateStore.init(directory:))
    }

    /// nil on missing or corrupt — the engine starts fresh rather than crash;
    /// the watermark rules make the failure direction duplicates, not gaps.
    public func load() -> MirrorState? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(MirrorState.self, from: data)
    }

    public func save(_ state: MirrorState) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(state).write(to: fileURL, options: .atomic)
    }
}
