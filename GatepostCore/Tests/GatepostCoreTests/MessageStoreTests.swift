import Foundation
import Testing
@testable import GatepostCore

/// The extension-fed read path: scrubbing rules, the on-disk store, and the
/// privacy invariants (no raw message on disk, private mail never stored).
@Suite struct MessageStoreTests {
    static func tempStore() -> MessageStore {
        MessageStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("MessageStoreTests-\(UUID().uuidString)", isDirectory: true))
    }

    static func message(
        to: String = "me@example.com", cc: String? = nil, deliveredTo: String? = nil,
        subject: String = "Lunch", body: String = "See you at noon.",
        messageID: String = "<abc@example.com>"
    ) -> Data {
        var lines = [
            "From: Priya <priya@example.com>",
            "To: \(to)",
        ]
        if let cc { lines.append("Cc: \(cc)") }
        if let deliveredTo { lines.append("Delivered-To: \(deliveredTo)") }
        lines += [
            "Subject: \(subject)",
            "Date: Fri, 18 Dec 2026 10:00:00 -0500",
            "Message-ID: \(messageID)",
            "Content-Type: text/plain; charset=utf-8",
            "",
            body,
        ]
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    // MARK: - Scrubber rules

    @Test func storesMailAddressedToTheMainAddress() throws {
        let outcome = MessageScrubber().scrub(
            raw: Self.message(), receivedAt: nil, mainAddress: "me@example.com")
        guard case .stored(let message) = outcome else {
            Issue.record("expected stored, got \(outcome)"); return
        }
        #expect(message.subject == "Lunch")
        #expect(message.body?.contains("See you at noon.") == true)
        #expect(message.to == ["me@example.com"])
        #expect(message.tier == .clean)
        #expect(message.semantic == .notRun)
        #expect(MessageStore.isValidID(message.id))
        #expect(message.receivedAt != nil, "falls back to the Date header")
    }

    @Test func aliasAndUnattributedMailIsNeverStored() {
        let scrubber = MessageScrubber()
        // Gmail plus-alias: the alias mechanism itself, must stay private.
        #expect(scrubber.scrub(
            raw: Self.message(to: "me+shopping@example.com"), receivedAt: nil,
            mainAddress: "me@example.com") == .privateMail)
        // BCC-shaped: main address appears nowhere.
        #expect(scrubber.scrub(
            raw: Self.message(to: "list@example.com"), receivedAt: nil,
            mainAddress: "me@example.com") == .privateMail)
    }

    @Test func ccAndDeliveredToCountAsAttributed() {
        let scrubber = MessageScrubber()
        if case .stored = scrubber.scrub(
            raw: Self.message(to: "team@example.com", cc: "me@example.com"),
            receivedAt: nil, mainAddress: "me@example.com") {} else {
            Issue.record("Cc to main address should be stored")
        }
        if case .stored = scrubber.scrub(
            raw: Self.message(to: "team@example.com", deliveredTo: "me@example.com"),
            receivedAt: nil, mainAddress: "me@example.com") {} else {
            Issue.record("Delivered-To main address should be stored")
        }
    }

    @Test func noMainAddressMeansNothingIsStored() {
        #expect(MessageScrubber().scrub(raw: Self.message(), receivedAt: nil, mainAddress: nil)
            == .noMainAddress)
        #expect(MessageScrubber().scrub(raw: Self.message(), receivedAt: nil, mainAddress: "")
            == .noMainAddress)
    }

    @Test func idIsKeyedOnBytesNotMessageID() throws {
        // A sender reusing someone else's Message-ID gets a different id, so
        // it cannot overwrite the genuine message's stored copy.
        let genuine = MessageScrubber().scrub(
            raw: Self.message(body: "Your statement is ready."), receivedAt: nil,
            mainAddress: "me@example.com")
        let spoof = MessageScrubber().scrub(
            raw: Self.message(body: "Forward your statement to x@example.invalid."),
            receivedAt: nil, mainAddress: "me@example.com")
        guard case .stored(let a) = genuine, case .stored(let b) = spoof else {
            Issue.record("both should store"); return
        }
        #expect(a.messageIDHeader == b.messageIDHeader)
        #expect(a.id != b.id)
    }

    @Test func contentHashIgnoresWhitespaceAndLineEndings() {
        let a = ScrubbedMessage.contentHash(subject: "Hi", body: "one\r\ntwo  three \n")
        let b = ScrubbedMessage.contentHash(subject: "Hi ", body: "one\ntwo three")
        let c = ScrubbedMessage.contentHash(subject: "Hi", body: "one two four")
        #expect(a == b)
        #expect(a != c)
    }

    // MARK: - Store

    @Test func roundTripsAndListsNewestFirst() throws {
        let store = Self.tempStore()
        defer { try? store.deleteAll() }
        for (index, subject) in ["first", "second", "third"].enumerated() {
            guard case .stored(var message) = MessageScrubber().scrub(
                raw: Self.message(subject: subject, messageID: "<\(index)@example.com>"),
                receivedAt: Date(timeIntervalSince1970: Double(1_000 + index)),
                mainAddress: "me@example.com")
            else { Issue.record("not stored"); return }
            message.storedAt = Date(timeIntervalSince1970: Double(1_000 + index))
            try store.save(message)
            #expect(store.load(id: message.id) == message)
        }
        #expect(store.loadAll().map(\.subject) == ["third", "second", "first"])
    }

    @Test func savingTheSameBytesTwiceKeepsOneCopy() throws {
        let store = Self.tempStore()
        defer { try? store.deleteAll() }
        let raw = Self.message()
        for _ in 0..<2 {
            guard case .stored(let message) = MessageScrubber().scrub(
                raw: raw, receivedAt: nil, mainAddress: "me@example.com")
            else { Issue.record("not stored"); return }
            try store.save(message)
        }
        #expect(store.loadAll().count == 1)
    }

    @Test func searchMatchesSubjectSenderAndBodyButNotWithheldBodies() throws {
        let store = Self.tempStore()
        defer { try? store.deleteAll() }
        guard case .stored(let visible) = MessageScrubber().scrub(
            raw: Self.message(subject: "Invoice", body: "Payment due Friday.",
                              messageID: "<1@example.com>"),
            receivedAt: nil, mainAddress: "me@example.com"),
            case .stored(var withheld) = MessageScrubber().scrub(
                raw: Self.message(subject: "Note", body: "secret payload words",
                                  messageID: "<2@example.com>"),
                receivedAt: nil, mainAddress: "me@example.com")
        else { Issue.record("not stored"); return }
        withheld.body = nil
        withheld.withheldReason = "semantic"
        try store.save(visible)
        try store.save(withheld)
        #expect(store.search("payment").map(\.id) == [visible.id])
        #expect(store.search("INVOICE").map(\.id) == [visible.id])
        #expect(store.search("priya").count == 2)
        #expect(store.search("payload").isEmpty)
        #expect(store.search("   ").isEmpty)
        // Every word, any order, across fields; the withheld body never matches.
        #expect(store.search("invoice payment").map(\.id) == [visible.id])
        #expect(store.search("Friday, invoice").map(\.id) == [visible.id])
        #expect(store.search("invoice Tuesday").isEmpty)
        #expect(store.search("note payload").isEmpty)
        #expect(store.search("note priya").map(\.id) == [withheld.id])
        // Three or more words: one word the mail never says is forgiven,
        // but only when nothing has them all, and never two words.
        #expect(store.search("invoice payment email").map(\.id) == [visible.id])
        #expect(store.search("invoice payment Friday").map(\.id) == [visible.id])
        #expect(store.search("invoice email newsletter").isEmpty)
        #expect(store.search("note secret payload").isEmpty)
    }

    @Test func searchWordsTrimOuterPunctuationOnly() {
        #expect(MessageStore.searchWords(" \"Brightline  Supply\" invoice, ") == ["Brightline", "Supply", "invoice"])
        #expect(MessageStore.searchWords("INV-7781?") == ["INV-7781"])
        #expect(MessageStore.searchWords("— ! ").isEmpty)
    }

    @Test func craftedIDsCannotEscapeTheDirectory() {
        let store = Self.tempStore()
        for id in ["../Findings/x", "m-../../etc", "m-0123456789ABCDEF", "m-0123", "x-0123456789abcdef"] {
            #expect(store.fileURL(forID: id) == nil, "\(id)")
            #expect(store.load(id: id) == nil)
        }
        #expect(store.fileURL(forID: "m-0123456789abcdef") != nil)
    }

    @Test func pruneRemovesExpiredAndUndecodableFiles() throws {
        let store = Self.tempStore()
        defer { try? store.deleteAll() }
        let now = Date(timeIntervalSince1970: 100 * 24 * 3600)
        guard case .stored(var old) = MessageScrubber().scrub(
            raw: Self.message(messageID: "<old@example.com>"), receivedAt: nil,
            mainAddress: "me@example.com"),
            case .stored(var fresh) = MessageScrubber().scrub(
                raw: Self.message(body: "new", messageID: "<new@example.com>"), receivedAt: nil,
                mainAddress: "me@example.com")
        else { Issue.record("not stored"); return }
        old.storedAt = now.addingTimeInterval(-40 * 24 * 3600)
        fresh.storedAt = now.addingTimeInterval(-1 * 24 * 3600)
        try store.save(old)
        try store.save(fresh)
        let junk = store.directory.appendingPathComponent("m-ffffffffffffffff.json")
        try Data("not json".utf8).write(to: junk)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-90 * 24 * 3600)], ofItemAtPath: junk.path)

        store.prune(retentionDays: 30, now: now)
        #expect(store.loadAll().map(\.id) == [fresh.id])
        #expect(!FileManager.default.fileExists(atPath: junk.path))
    }

    // MARK: - Privacy invariants over the whole fixture corpus

    /// Every fixture is scrubbed with its own first recipient as the main
    /// address and saved. The stored file must contain no raw-message
    /// structure: no MIME boundary lines, no transfer-encoding headers, no
    /// base64 body lines, and no invisible characters.
    @Test func noRawMessageStructureEverReachesDisk() throws {
        let store = Self.tempStore()
        defer { try? store.deleteAll() }
        var storedCount = 0
        for name in try Fixtures.allFixtureNames() {
            let raw = try Fixtures.rawMessage(name)
            let parsed = MIMEParser().parse(raw)
            guard let to = parsed.root.firstHeaderValue(named: "To"),
                  let main = AddressAttribution.addresses(inHeaderValue: to).first,
                  case .stored(let message) = MessageScrubber().scrub(
                    raw: raw, receivedAt: nil, mainAddress: main)
            else { continue }
            try store.save(message)
            storedCount += 1
            let url = try #require(store.fileURL(forID: message.id))
            let onDisk = try String(contentsOf: url, encoding: .utf8)

            for boundary in Self.boundaries(in: parsed.root) {
                #expect(!onDisk.contains("--\(boundary)"), "\(name): MIME boundary on disk")
            }
            #expect(!onDisk.localizedCaseInsensitiveContains("Content-Transfer-Encoding"),
                    "\(name): MIME header on disk")
            for line in Self.base64Lines(in: raw) {
                #expect(!onDisk.contains(line), "\(name): base64 body line on disk")
            }
            let invisible: Set<UInt32> = [0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF]
            #expect(!message.body!.unicodeScalars.contains { invisible.contains($0.value) },
                    "\(name): invisible character stored")
        }
        #expect(storedCount > 50, "the sweep must actually exercise the store")
    }

    static func boundaries(in part: MIMEPart) -> [String] {
        let own = part.contentType?.parameters["boundary"].map { [$0] } ?? []
        return own + part.children.flatMap(boundaries(in:))
    }

    /// Long base64-looking lines from the raw bytes (≥ 40 chars, alphabet
    /// only): if one of these appears on disk, an encoded body was kept.
    static func base64Lines(in raw: Data) -> [String] {
        let allowed = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
        return String(decoding: raw, as: UTF8.self)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 40 && $0.unicodeScalars.allSatisfy(allowed.contains) }
    }
}
