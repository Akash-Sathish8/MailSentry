import Foundation

/// Append-only diagnostic log in the app-group container.
///
/// Thrown errors do not surface usefully across Mail's XPC boundary (localized
/// descriptions are lost), so the extension logs to a file instead. The API
/// takes a code and detail string — callers pass diagnostic codes and
/// durations, never message content, and there is deliberately no overload
/// that accepts message-derived text.
public struct DiagnosticLog: Sendable {
    public enum Level: String, Sendable {
        case info
        case warn
        case error
    }

    public let fileURL: URL
    /// Rotation threshold; one generation (`.1`) is kept.
    public static let maxBytes = 1_048_576

    /// Serializes append + rotate across the process. Mail invokes `decideAction`
    /// concurrently during a batch download, and each invocation makes its own
    /// `DiagnosticLog`; without this, unsynchronized seek-to-end writes interleave
    /// or clobber each other and rotation races the writers.
    private static let writeQueue = DispatchQueue(label: "com.akashsathish.mailsentry.diagnosticlog")

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func appGroupExtensionLog() -> DiagnosticLog? {
        AppGroup.logsDirectory.map {
            DiagnosticLog(fileURL: $0.appendingPathComponent("extension.log"))
        }
    }

    public func append(_ level: Level, code: String, detail: String = "") {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(timestamp) \(level.rawValue) \(code)\(detail.isEmpty ? "" : " \(detail)")\n"
        let directory = fileURL.deletingLastPathComponent()

        Self.writeQueue.sync {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            rotateIfNeeded()

            if let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
            } else {
                try? Data(line.utf8).write(to: fileURL, options: .atomic)
            }
        }
    }

    private func rotateIfNeeded() {
        guard let size = try? FileManager.default
            .attributesOfItem(atPath: fileURL.path)[.size] as? Int,
            size > Self.maxBytes else { return }
        let rotated = fileURL.appendingPathExtension("1")
        try? FileManager.default.removeItem(at: rotated)
        try? FileManager.default.moveItem(at: fileURL, to: rotated)
    }
}
