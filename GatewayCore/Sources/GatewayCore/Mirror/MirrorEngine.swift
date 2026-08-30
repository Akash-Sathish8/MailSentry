import Foundation
import GatepostCore

/// One poll cycle of the safe-mailbox mirror: new source mail → attribution
/// filter → sanitize/rebuild → APPEND into the destination. The 60-second
/// cadence, launchd wiring, and credential loading live in the helper (M4);
/// the engine is a pure cycle over injected sessions so two scripted
/// transports can drive every scenario in tests.
///
/// Watermark discipline (spec-locked): `inFlight` is journaled before APPEND;
/// the watermark advances per message only after APPEND OK (or a deliberate
/// skip). Crash recovery dedups against the destination by Message-ID. The
/// failure direction is duplicate-not-gap. On a persistent APPEND failure the
/// cycle halts with an app-visible error rather than advancing past an
/// unmirrored message.
public struct MirrorEngine: Sendable {
    public struct Dependencies: Sendable {
        /// Factories return ready-to-use sessions. The source is always a
        /// connected, authenticated client — fresh TLS+LOGIN per cycle is a
        /// deliberate spec trade. The destination is whatever store backs the
        /// safe mailbox.
        public var sourceSession: @Sendable () async throws -> IMAPClient
        public var destinationSession: @Sendable () async throws -> any MirrorDestinationSession
        /// From/To of the UIDVALIDITY-reset notice message.
        public var destinationAddress: String
        public var builder: MirrorMessageBuilder
        public var state: MirrorStateStore
        public var attribution: AddressAttribution
        public var activity: ActivityLog?
        public var findings: FindingStore?
        public var sourceMailbox: String
        public var destinationMailbox: String
        /// Provider-throttling batch cap per cycle.
        public var batchLimit: Int
        /// How many recent destination messages the crash-recovery dedup scans.
        public var dedupWindow: Int
        public var recentIDCap: Int
        /// "email|imaphost" of the configured source account. Empty = unknown
        /// (legacy callers); non-empty lets the cycle detect an account
        /// switch, which UIDVALIDITY cannot — Gmail pins INBOX to 1 across
        /// accounts.
        public var sourceAccountIdentity: String

        public init(
            sourceSession: @escaping @Sendable () async throws -> IMAPClient,
            destinationSession: @escaping @Sendable () async throws -> any MirrorDestinationSession,
            destinationAddress: String,
            builder: MirrorMessageBuilder = MirrorMessageBuilder(),
            state: MirrorStateStore,
            attribution: AddressAttribution,
            activity: ActivityLog? = nil,
            findings: FindingStore? = nil,
            sourceMailbox: String = "INBOX",
            destinationMailbox: String = "INBOX",
            batchLimit: Int = 50,
            dedupWindow: Int = 100,
            recentIDCap: Int = 500,
            sourceAccountIdentity: String = ""
        ) {
            self.sourceSession = sourceSession
            self.destinationSession = destinationSession
            self.destinationAddress = destinationAddress
            self.builder = builder
            self.state = state
            self.attribution = attribution
            self.activity = activity
            self.findings = findings
            self.sourceMailbox = sourceMailbox
            self.destinationMailbox = destinationMailbox
            self.batchLimit = batchLimit
            self.dedupWindow = dedupWindow
            self.recentIDCap = recentIDCap
            self.sourceAccountIdentity = sourceAccountIdentity
        }
    }

    public struct CycleOutcome: Sendable, Equatable {
        public var mirrored = 0
        public var keptPrivate = 0
        public var skipped = 0
        public var stubs = 0
        public var haltError: String?

        public init() {}
    }

    private let deps: Dependencies

    public init(dependencies: Dependencies) {
        self.deps = dependencies
    }

    public func runCycle() async -> CycleOutcome {
        var outcome = CycleOutcome()
        var state = deps.state.load() ?? MirrorState()
        var source: IMAPClient?
        var destination: (any MirrorDestinationSession)?

        do {
            let src = try await deps.sourceSession()
            source = src
            try await process(
                source: src, destination: &destination, state: &state, outcome: &outcome)
            state.lastError = nil
        } catch {
            state.lastError = "\(error)"
            outcome.haltError = state.lastError
        }

        state.lastCycleAt = Date()
        try? deps.state.save(state)
        if let source { await source.logout() }
        if let destination { await destination.logout() }
        return outcome
    }

    // MARK: - Cycle body

    private func process(
        source: IMAPClient, destination: inout (any MirrorDestinationSession)?,
        state: inout MirrorState, outcome: inout CycleOutcome
    ) async throws {
        let mailbox = try await source.examine(deps.sourceMailbox)
        let uidValidity = mailbox.uidValidity ?? 0
        // UIDNEXT−1 is the newest existing UID; servers that omit UIDNEXT
        // fall back to max(UID SEARCH ALL) per spec.
        let baseline: Int
        if let uidNext = mailbox.uidNext {
            baseline = uidNext - 1
        } else {
            baseline = try await source.uidSearch("ALL").max() ?? 0
        }

        // Account switch: UIDVALIDITY cannot detect it — Gmail pins INBOX to 1
        // on many accounts — so compare the configured identity instead. The
        // stored copies and the watermark belong to the old account: wipe the
        // safe mailbox and restart from the new account's baseline. State with
        // no recorded identity is treated as switched; serving mail that might
        // be another account's is the worse failure direction.
        if !deps.sourceAccountIdentity.isEmpty,
            state.sourceAccount != deps.sourceAccountIdentity {
            if state.uidValidity != nil || state.lastMirroredUID != nil {
                let dest = try await openDestination(&destination)
                try await dest.reset()
                let notice = try RFC5322Builder.build(OutgoingMessage(
                    fromAddress: deps.destinationAddress,
                    to: [deps.destinationAddress],
                    subject: "MailSentry mirror notice: gateway account changed",
                    bodyText: """
                        The gateway account changed, so MailSentry reset the safe \
                        mailbox and removed the previous account's sanitized \
                        copies. Mirroring starts from now for the new account; \
                        older messages remain in the real inbox.
                        """,
                    date: Date()))
                _ = try await dest.append(
                    mailbox: deps.destinationMailbox, message: notice, internalDate: nil)
                state = MirrorState(sourceAccount: deps.sourceAccountIdentity)
                state.uidValidity = uidValidity
                state.lastMirroredUID = baseline
                await log("account-switch-reset", uid: nil, outcome: "baseline=\(baseline)")
                return
            }
            state.sourceAccount = deps.sourceAccountIdentity
        }

        // First run: record the baseline and mirror only what arrives later.
        guard let watermark = state.lastMirroredUID, let knownValidity = state.uidValidity else {
            state.uidValidity = uidValidity
            state.lastMirroredUID = baseline
            await log("initialized", uid: nil, outcome: "baseline=\(baseline)")
            return
        }

        // UIDVALIDITY change: every stored UID is void. Reset the watermark,
        // tell the user via a notice in the safe mailbox, never mass re-mirror.
        if knownValidity != uidValidity {
            let dest = try await openDestination(&destination)
            let notice = try RFC5322Builder.build(OutgoingMessage(
                fromAddress: deps.destinationAddress,
                to: [deps.destinationAddress],
                subject: "MailSentry mirror notice: mailbox history was reset",
                bodyText: """
                    The mail provider reset this mailbox's identity (UIDVALIDITY changed), \
                    so MailSentry restarted the mirror from now. Older messages were not \
                    copied again; they remain in your real inbox.
                    """,
                date: Date()))
            _ = try await dest.append(
                mailbox: deps.destinationMailbox, message: notice, internalDate: nil)
            state.uidValidity = uidValidity
            state.lastMirroredUID = baseline
            state.inFlight = []
            await log("uidvalidity-reset", uid: nil, outcome: "baseline=\(baseline)")
            return
        }

        // Unclean shutdown: an APPEND may or may not have landed. Ask the
        // destination; present → advance past it, absent → re-mirror below.
        if !state.inFlight.isEmpty {
            let dest = try await openDestination(&destination)
            let recent = try await recentDestinationMessageIDs(dest)
            for entry in state.inFlight where recent.contains(entry.messageID) {
                state.lastMirroredUID = max(state.lastMirroredUID ?? 0, entry.uid)
                pushRecent(&state, entry.messageID)
                outcome.skipped += 1
                await log("recovered", uid: entry.uid, outcome: "already-delivered")
            }
            state.inFlight = []
            try deps.state.save(state)
        }

        // RFC 3501 range semantics: `UID N:*` returns the highest existing
        // UID even when nothing is new — the client-side filter is mandatory.
        let effectiveWatermark = state.lastMirroredUID ?? watermark
        let found = try await source.uidSearch("UID \(effectiveWatermark + 1):*")
        let newUIDs = found.filter { $0 > effectiveWatermark }.sorted().prefix(deps.batchLimit)
        guard !newUIDs.isEmpty else { return }

        let summaries = Dictionary(
            try await source.fetchSummaries(uids: Array(newUIDs)).map { ($0.uid, $0) },
            uniquingKeysWith: { first, _ in first })

        for uid in newUIDs {
            guard let summary = summaries[uid] else {
                // No summary returned: we know nothing about it. Fail closed —
                // do not mirror — but advance so the cycle cannot wedge.
                state.lastMirroredUID = uid
                try deps.state.save(state)
                outcome.skipped += 1
                await log("skip", uid: uid, outcome: "no-summary")
                continue
            }

            if summary.hasMirrorHeader {
                state.lastMirroredUID = uid
                try deps.state.save(state)
                outcome.skipped += 1
                await log("skip", uid: uid, outcome: "already-a-mirror-copy")
                continue
            }

            if !deps.attribution.isAttributed(summary) {
                // Deliberately private, not a failure: advance the watermark.
                // Counts only — never sender or subject.
                let bucket = deps.attribution.matchedAlias(summary) ?? "other"
                state.privateCounts[bucket, default: 0] += 1
                state.lastMirroredUID = uid
                try deps.state.save(state)
                outcome.keptPrivate += 1
                await log("private", uid: uid, outcome: "kept-private")
                continue
            }

            if let messageID = summary.envelope?.messageID,
               state.recentMessageIDs.contains(messageID) {
                state.lastMirroredUID = uid
                try deps.state.save(state)
                outcome.skipped += 1
                await log("skip", uid: uid, outcome: "recently-mirrored")
                continue
            }

            try await mirror(
                uid: uid, summary: summary, uidValidity: uidValidity,
                source: source, destination: &destination, state: &state, outcome: &outcome)
        }
    }

    private func mirror(
        uid: Int, summary: MessageSummary, uidValidity: Int,
        source: IMAPClient, destination: inout (any MirrorDestinationSession)?,
        state: inout MirrorState, outcome: inout CycleOutcome
    ) async throws {
        var built: MirrorMessageBuilder.Built
        var raw: Data?
        do {
            let bytes = try await source.fetchBody(uid: uid)
            raw = bytes
            built = deps.builder.build(
                raw: bytes, mailbox: deps.sourceMailbox, uidValidity: uidValidity, uid: uid)
        } catch let error as IMAPError where error.kind == .tooLarge {
            built = deps.builder.stub(
                reason: .oversize(sizeBytes: summary.size), summary: summary,
                mailbox: deps.sourceMailbox, uidValidity: uidValidity, uid: uid)
        }

        // Journal before APPEND: if we die between here and the watermark
        // advance, the next cycle dedups against the destination.
        state.inFlight = [MirrorState.InFlight(uid: uid, messageID: built.messageID)]
        try deps.state.save(state)

        let dest = try await openDestination(&destination)
        do {
            try await appendWithRetry(dest, built.data, internalDate: summary.internalDate)
        } catch {
            // Retry exhausted: try an honest stub so the safe mailbox still
            // shows that a message exists.
            let stub = deps.builder.stub(
                reason: .appendFailed, summary: summary,
                mailbox: deps.sourceMailbox, uidValidity: uidValidity, uid: uid)
            state.inFlight = [MirrorState.InFlight(uid: uid, messageID: stub.messageID)]
            try deps.state.save(state)
            do {
                _ = try await dest.append(
                    mailbox: deps.destinationMailbox, message: stub.data, internalDate: nil)
                built = stub
            } catch {
                // Halt: keep inFlight (the APPEND may have half-landed; next
                // cycle dedups), keep the watermark, surface the error.
                await log("halt", uid: uid, outcome: "append-failed")
                throw IMAPError(
                    kind: .commandFailed,
                    message: "APPEND failed for uid \(uid) after retry and stub: \(error)")
            }
        }

        state.lastMirroredUID = uid
        state.inFlight = []
        pushRecent(&state, built.messageID)
        if built.isStub {
            state.stubCount += 1
            outcome.stubs += 1
        } else {
            state.mirroredCount += 1
            outcome.mirrored += 1
        }
        try deps.state.save(state)
        await log(
            built.isStub ? "stub" : "mirrored", uid: uid, tier: built.tier.rawValue, outcome: "ok")

        // Findings flow into the same record pipeline as the extension and
        // gateway, deduped by fingerprint at the store.
        if !built.verdict.findings.isEmpty, let store = deps.findings, let raw {
            let parsed = MIMEParser().parse(raw)
            try? store.save(FindingRecord.make(
                raw: raw, parsed: parsed, verdict: built.verdict, source: .mirror))
        }
    }

    // MARK: - Helpers

    private func appendWithRetry(
        _ destination: any MirrorDestinationSession, _ message: Data, internalDate: String?
    ) async throws {
        do {
            _ = try await destination.append(
                mailbox: deps.destinationMailbox, message: message, internalDate: internalDate)
        } catch {
            _ = try await destination.append(
                mailbox: deps.destinationMailbox, message: message, internalDate: internalDate)
        }
    }

    private func openDestination(
        _ destination: inout (any MirrorDestinationSession)?
    ) async throws -> any MirrorDestinationSession {
        if let destination { return destination }
        let client = try await deps.destinationSession()
        destination = client
        return client
    }

    /// Message-IDs of the destination's most recent messages — the crash
    /// recovery dedup window. Message-ID is the only header Gmail's IMAP
    /// SEARCH honors, hence the summary comparison instead of a search.
    private func recentDestinationMessageIDs(
        _ destination: any MirrorDestinationSession
    ) async throws -> Set<String> {
        _ = try await destination.examine(deps.destinationMailbox)
        let uids = try await destination.uidSearch("ALL").sorted().suffix(deps.dedupWindow)
        guard !uids.isEmpty else { return [] }
        let summaries = try await destination.fetchSummaries(uids: Array(uids))
        return Set(summaries.compactMap { $0.envelope?.messageID })
    }

    private func pushRecent(_ state: inout MirrorState, _ messageID: String) {
        state.recentMessageIDs.removeAll { $0 == messageID }
        state.recentMessageIDs.append(messageID)
        if state.recentMessageIDs.count > deps.recentIDCap {
            state.recentMessageIDs.removeFirst(state.recentMessageIDs.count - deps.recentIDCap)
        }
    }

    private func log(_ tool: String, uid: Int?, tier: String? = nil, outcome: String) async {
        await deps.activity?.append(ActivityEntry(
            tool: "mirror.\(tool)",
            argsSummary: uid.map { "uid=\($0)" } ?? "",
            verdictTier: tier, durationMs: 0, outcome: outcome))
    }
}
