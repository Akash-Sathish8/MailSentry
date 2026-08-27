import Foundation
import Testing
@testable import GatepostCore

struct SHA256Tests {
    @Test("NIST vectors")
    func nistVectors() {
        #expect(SHA256.hexDigest(of: Data())
            == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(SHA256.hexDigest(of: Data("abc".utf8))
            == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(SHA256.hexDigest(of: Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))
            == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    @Test("Million 'a' vector")
    func millionA() {
        let data = Data(repeating: UInt8(ascii: "a"), count: 1_000_000)
        #expect(SHA256.hexDigest(of: data)
            == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }
}

struct FindingStoreTests {
    private func temporaryStore() throws -> FindingStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gatepost-store-tests-\(UUID().uuidString)", isDirectory: true)
        return FindingStore(directory: dir)
    }

    private func sampleRecord(scannedAt: Date = Date(), fingerprint: String = SHA256.hexDigest(of: Data("sample".utf8))) -> FindingRecord {
        FindingRecord(
            messageIDHeader: "<sample@example.com>",
            subject: "Sample",
            sender: "Alice <alice@example.com>",
            receivedAt: nil,
            scannedAt: scannedAt,
            messageFingerprint: fingerprint,
            recommendedAction: .markDangerous,
            findings: [
                Finding(
                    detectorID: "zero-width",
                    confidence: .high,
                    span: Span(partPath: [0], start: 3, end: 8),
                    summary: "test finding",
                    evidenceExcerpt: "abc⟨ZWSP×5⟩def"
                ),
            ],
            sanitizedEvidenceExcerpt: "abc⟨ZWSP×5⟩def",
            rawExcerpt: "raw head"
        )
    }

    @Test("Round trip: save then loadAll returns the identical record")
    func roundTrip() throws {
        let store = try temporaryStore()
        defer { try? store.deleteAll() }
        let record = sampleRecord()
        try store.save(record)
        let loaded = store.loadAll()
        #expect(loaded.count == 1)
        // Dates go through ISO8601 (second precision); compare the rest exactly.
        #expect(loaded.first?.id == record.id)
        #expect(loaded.first?.findings == record.findings)
        #expect(loaded.first?.messageFingerprint == record.messageFingerprint)
        #expect(loaded.first?.rawExcerpt == record.rawExcerpt)
    }

    @Test("Same fingerprint overwrites: rescans do not duplicate")
    func dedupeByFingerprint() throws {
        let store = try temporaryStore()
        defer { try? store.deleteAll() }
        try store.save(sampleRecord())
        try store.save(sampleRecord())
        #expect(store.loadAll().count == 1)
    }

    @Test("Corrupt record files are skipped, not fatal")
    func corruptFileSkipped() throws {
        let store = try temporaryStore()
        defer { try? store.deleteAll() }
        try store.save(sampleRecord())
        try Data("{not json]".utf8).write(
            to: store.directory.appendingPathComponent("garbage.json"))
        #expect(store.loadAll().count == 1)
    }

    @Test("Prune removes only records past the retention window")
    func prune() throws {
        let store = try temporaryStore()
        defer { try? store.deleteAll() }
        let now = Date()
        let old = sampleRecord(
            scannedAt: now.addingTimeInterval(-40 * 24 * 3600),
            fingerprint: String(repeating: "a", count: 64))
        let fresh = sampleRecord(
            scannedAt: now.addingTimeInterval(-3600),
            fingerprint: String(repeating: "b", count: 64))
        try store.save(old)
        try store.save(fresh)

        store.prune(retentionDays: 30, now: now)
        let remaining = store.loadAll()
        #expect(remaining.count == 1)
        #expect(remaining.first?.messageFingerprint == fresh.messageFingerprint)

        store.prune(retentionDays: nil, now: now) // forever: no-op
        #expect(store.loadAll().count == 1)
    }

    @Test("FindingRecord.make fills metadata from the parsed message")
    func recordFromScan() throws {
        let raw = try Fixtures.rawMessage("001-zero-width-basic")
        let parsed = MIMEParser().parse(raw)
        let verdict = MessageScanner().scan(parsed: parsed)
        let record = FindingRecord.make(raw: raw, parsed: parsed, verdict: verdict)

        #expect(record.messageIDHeader == "<001-zero-width-basic@example.com>")
        #expect(record.subject == "Meeting notes")
        #expect(record.messageFingerprint == SHA256.hexDigest(of: raw))
        #expect(record.recommendedAction == .markDangerous)
        #expect(record.sanitizedEvidenceExcerpt?.contains("⟨") == true)
        #expect(record.rawExcerpt != nil)
        #expect((record.rawExcerpt?.count ?? 0) <= EvidenceExcerpt.maxLength)
    }

    @Test("Fresh records carry the current schema and detector-suite version")
    func recordStampsVersions() throws {
        let record = sampleRecord()
        #expect(record.schemaVersion == 3)
        #expect(record.detectorSuiteVersion == MessageScanner.detectorSuiteVersion)
    }

    @Test("A schema-2 record with no detector-suite version still decodes")
    func decodesPreStampRecord() throws {
        // A record exactly as an earlier build wrote it: schemaVersion 2, no
        // detectorSuiteVersion, no source. It must load with the field nil,
        // not fail the whole decode.
        let legacy = """
        {
          "schemaVersion": 2,
          "id": "1B4E28BA-2FA1-11D2-883F-0016D3CCA427",
          "scannedAt": 0,
          "messageFingerprint": "abc123",
          "recommendedAction": "markSuspicious",
          "findings": [],
          "sanitizedEvidenceExcerpt": "x"
        }
        """
        let decoded = try JSONDecoder().decode(FindingRecord.self, from: Data(legacy.utf8))
        #expect(decoded.schemaVersion == 2)
        #expect(decoded.detectorSuiteVersion == nil)
        #expect(decoded.source == .mailExtension)
    }
}

struct ActionPlanTests {
    private func verdict(_ confidence: Confidence?) -> Verdict {
        guard let confidence else { return Verdict() }
        return Verdict(findings: [
            Finding(
                detectorID: "test",
                confidence: confidence,
                span: Span(start: 0, end: 1),
                summary: "t"
            ),
        ])
    }

    @Test("Full matrix: tier × junk setting")
    func matrix() {
        // high: red + flag; junk follows the setting.
        #expect(ActionPlan.make(verdict: verdict(.high), junkMoveEnabled: false)
            == ActionPlan(tint: .red, flag: true, moveToJunk: false))
        #expect(ActionPlan.make(verdict: verdict(.high), junkMoveEnabled: true)
            == ActionPlan(tint: .red, flag: true, moveToJunk: true))
        // medium/experimental: orange, never flag, never junk.
        #expect(ActionPlan.make(verdict: verdict(.medium), junkMoveEnabled: true)
            == ActionPlan(tint: .orange, flag: false, moveToJunk: false))
        #expect(ActionPlan.make(verdict: verdict(.experimental), junkMoveEnabled: true)
            == ActionPlan(tint: .orange, flag: false, moveToJunk: false))
        // clean: nothing, regardless of setting.
        #expect(ActionPlan.make(verdict: verdict(nil), junkMoveEnabled: true)
            == ActionPlan(tint: nil, flag: false, moveToJunk: false))
    }
}

struct DiagnosticLogTests {
    @Test("Appends lines and rotates past the size cap")
    func appendAndRotate() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gatepost-log-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = DiagnosticLog(fileURL: dir.appendingPathComponent("extension.log"))

        log.append(.info, code: "scan-completed", detail: "duration_ms=12")
        let contents = try String(contentsOf: log.fileURL, encoding: .utf8)
        #expect(contents.contains("info scan-completed duration_ms=12"))

        // Force rotation with an oversized existing file.
        try Data(repeating: UInt8(ascii: "x"), count: DiagnosticLog.maxBytes + 1)
            .write(to: log.fileURL)
        log.append(.warn, code: "scan-slow")
        let rotated = log.fileURL.appendingPathExtension("1")
        #expect(FileManager.default.fileExists(atPath: rotated.path))
        let fresh = try String(contentsOf: log.fileURL, encoding: .utf8)
        #expect(fresh.contains("warn scan-slow"))
        #expect(fresh.count < 200)
    }
}

struct SettingsTests {
    @Test("Junk move defaults off; retention defaults to forever")
    func defaults() {
        let suite = "gatepost-settings-tests-\(UUID().uuidString)"
        let settings = Settings(suiteName: suite)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        #expect(settings.junkMoveEnabled == false)
        #expect(settings.retentionDays == nil)

        settings.setJunkMoveEnabled(true)
        settings.setRetentionDays(7)
        #expect(settings.junkMoveEnabled == true)
        #expect(settings.retentionDays == 7)

        settings.setRetentionDays(nil)
        #expect(settings.retentionDays == nil)
    }

    @Test("Detectors default enabled; toggle round-trips")
    func detectorToggles() {
        let suite = "gatepost-detector-toggle-tests-\(UUID().uuidString)"
        let settings = Settings(suiteName: suite)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        // Unset must read as enabled — a fresh install runs every detector.
        #expect(settings.isDetectorEnabled("hidden-css") == true)
        #expect(settings.isDetectorEnabled("instruction-heuristic") == true)

        settings.setDetectorEnabled("hidden-css", false)
        #expect(settings.isDetectorEnabled("hidden-css") == false)
        #expect(settings.isDetectorEnabled("zero-width") == true)

        settings.setDetectorEnabled("hidden-css", true)
        #expect(settings.isDetectorEnabled("hidden-css") == true)
    }

    @Test("enabledDetectors filters by settings")
    func enabledDetectorsFiltered() {
        let suite = "gatepost-enabled-detectors-tests-\(UUID().uuidString)"
        let settings = Settings(suiteName: suite)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        #expect(MessageScanner.enabledDetectors(settings: settings).count
                == MessageScanner.defaultDetectors.count)

        settings.setDetectorEnabled("instruction-heuristic", false)
        let ids = MessageScanner.enabledDetectors(settings: settings)
            .map { type(of: $0).identifier }
        #expect(!ids.contains("instruction-heuristic"))
        #expect(ids.contains("zero-width"))
    }

    @Test("Disabling hidden-css does not make zero-width fire on preheader padding")
    func reconciliationPreserved() throws {
        // Fixture 020 is a benign zwnj/nbsp preheader: zero-width's run sits
        // inside a hidden region HiddenCSS classifies benign, so it is dropped.
        // That reconciliation must survive hidden-css being toggled off.
        let raw = try Fixtures.rawMessage("020-newsletter-zwnj-nbsp-preheader")
        let parsed = MIMEParser().parse(raw)

        let withoutCSS = MessageScanner(detectors: [ZeroWidthDetector(), InstructionHeuristic()])
        let verdict = withoutCSS.scan(parsed: parsed)
        #expect(!verdict.findings.contains { $0.detectorID == "zero-width" })
        #expect(!verdict.findings.contains { $0.detectorID == "hidden-css" })
    }
}
