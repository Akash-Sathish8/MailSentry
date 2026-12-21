import Foundation
import Testing
@testable import GatepostCore

@Suite struct ExtensionActivityTests {
    private func withTempLog(_ contents: String, _ body: (URL) throws -> Void) throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mailsentry-activity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("extension.log")
        try contents.data(using: .utf8)!.write(to: url)
        try body(url)
    }

    @Test("Absent log yields nil")
    func absent() {
        let url = URL(fileURLWithPath: "/no/such/mailsentry/extension.log")
        #expect(ExtensionActivity.lastScan(logURL: url) == nil)
    }

    @Test("Log without scan lines yields nil")
    func noScanLines() throws {
        try withTempLog("2026-08-23T10:00:00Z error app-group-unavailable\n") { url in
            #expect(ExtensionActivity.lastScan(logURL: url) == nil)
        }
    }

    @Test("Returns the latest scan timestamp across mixed lines")
    func latestScan() throws {
        let log = """
        2026-08-23T10:00:00Z info scan-completed duration_ms=30 findings=0 diagnostics=0
        2026-08-23T10:05:00Z error record-save-failed
        2026-08-23T10:10:00Z warn scan-slow duration_ms=1200 findings=2 diagnostics=0
        2026-08-23T10:02:00Z info scan-completed duration_ms=12 findings=1 diagnostics=0

        """
        try withTempLog(log) { url in
            let expected = ISO8601DateFormatter().date(from: "2026-08-23T10:10:00Z")
            #expect(ExtensionActivity.lastScan(logURL: url) == expected)
        }
    }

    @Test("Only the tail is read for a large log")
    func tailOnly() throws {
        let filler = String(
            repeating: "2026-08-20T00:00:00Z info scan-completed duration_ms=1 findings=0 diagnostics=0\n",
            count: 2000)
        let recent = "2026-08-23T12:00:00Z info scan-completed duration_ms=5 findings=0 diagnostics=0\n"
        try withTempLog(filler + recent) { url in
            let expected = ISO8601DateFormatter().date(from: "2026-08-23T12:00:00Z")
            #expect(ExtensionActivity.lastScan(logURL: url) == expected)
        }
    }

    @Test("A flood of body-pending lines does not hide the last scan")
    func bodyPendingFlood() throws {
        var log = "2026-12-20T21:41:35Z info scan-completed duration_ms=45 findings=0 diagnostics=0 bytes=93740 stored=private\n"
        log += String(repeating: "2026-12-20T21:45:44Z info body-pending raw=nil\n", count: 16_000)
        try withTempLog(log) { url in
            let expected = ISO8601DateFormatter().date(from: "2026-12-20T21:41:35Z")
            #expect(ExtensionActivity.lastScan(logURL: url) == expected)
        }
    }
}
