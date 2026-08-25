import Foundation

/// Sliding-window send counter, persisted so the cap survives gateway
/// restarts. Two MCP clients may each run a gateway helper against the same
/// file, so the read-modify-write is guarded by a cross-process lock. This is
/// a backstop on top of per-action approval, not a substitute.
public struct RateLimiter: Sendable {
    public let fileURL: URL
    private let lockURL: URL

    public init(directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.fileURL = directory.appendingPathComponent("send-times.json")
        self.lockURL = directory.appendingPathComponent("send-times.lock")
    }

    public func allowsSend(at date: Date = Date(), perHour: Int) -> Bool {
        withLock { recentSends(at: date).count < perHour }
    }

    public func recordSend(at date: Date = Date()) {
        withLock {
            var times = recentSends(at: date)
            times.append(date)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try? (try? encoder.encode(times))?.write(to: fileURL, options: .atomic)
        }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        guard let lock = FileLock(url: lockURL) else { return body() }
        return lock.withLock(body)
    }

    private func recentSends(at date: Date) -> [Date] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let cutoff = date.addingTimeInterval(-3600)
        return ((try? decoder.decode([Date].self, from: data)) ?? [])
            .filter { $0 > cutoff && $0 <= date }
    }
}
