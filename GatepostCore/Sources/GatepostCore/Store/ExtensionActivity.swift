import Foundation

/// Derives "has the extension run, and when did it last scan?" from the
/// diagnostic log the extension writes in the app group.
///
/// MailKit gives the app no API to query whether the extension is *enabled*, so
/// the only honest signal is activity: every scan (including clean ones) appends
/// a `scan-completed`/`scan-slow` line, so the timestamp of the last such line
/// is a true "last scan" time. Absence of the log means "no scan yet" — which
/// the UI presents as a combined waiting/enable state, never as an error.
public enum ExtensionActivity: Sendable {
    /// The scan-result codes `MailExtension` logs on every message.
    static let scanCodes = ["scan-completed", "scan-slow"]
    /// Only the tail matters; a rotated log is capped at 1 MB, and reading the
    /// last window keeps this cheap even if that grows.
    static let tailBytes = 64 * 1024

    /// Timestamp of the most recent scan line in `logURL`, or nil if the log is
    /// absent or has no scan lines yet.
    public static func lastScan(logURL: URL) -> Date? {
        guard let handle = try? FileHandle(forReadingFrom: logURL) else { return nil }
        defer { try? handle.close() }

        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd(), let text = String(data: data, encoding: .utf8)
        else { return nil }

        let formatter = ISO8601DateFormatter()
        var latest: Date?
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 2)
            guard fields.count >= 3, Self.scanCodes.contains(String(fields[2].prefix(while: { $0 != " " })))
            else { continue }
            guard let date = formatter.date(from: String(fields[0])) else { continue }
            if latest == nil || date > latest! { latest = date }
        }
        return latest
    }

    /// Convenience for the app: reads the app-group extension log.
    public static func lastScanFromAppGroup() -> Date? {
        AppGroup.logsDirectory
            .map { $0.appendingPathComponent("extension.log") }
            .flatMap { lastScan(logURL: $0) }
    }
}
