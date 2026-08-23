import Foundation
import GatepostCore
import MailKit

/// Principal class Mail loads for the extension. It only vends a message-action
/// handler; MailSentry has no compose-side or content-blocker behavior in v1.
final class MailExtension: NSObject, MEExtension {
    func handlerForMessageActions() -> MEMessageActionHandler {
        MessageActionHandler()
    }
}

/// Thin adapter: raw message bytes in → GatepostCore verdict → Mail action out.
/// All analysis, the action mapping, and persistence live in the package;
/// this file only translates types and hops off Mail's calling thread.
///
/// `nonisolated` opts the handler out of the target's MainActor default —
/// Mail may call from any queue, and scanning must not touch the main actor.
nonisolated final class MessageActionHandler: NSObject, MEMessageActionHandler {
    func decideAction(
        for message: MEMessage,
        completionHandler: @escaping (MEMessageActionDecision?) -> Void
    ) {
        // Metadata pass: the body has not downloaded yet. Deciding takes
        // microseconds (well inside the 50 ms budget) — ask Mail to call
        // again once bytes exist.
        guard let rawData = message.rawData else {
            completionHandler(.invokeAgainWithBody)
            return
        }

        let subject = message.subject
        let sender = message.fromAddress.rawString
        // NS_REFINED_FOR_SWIFT without an overlay refinement — the double-
        // underscore import is the only spelling MailKit offers.
        let receivedAt = message.__dateReceived

        Task.detached(priority: .userInitiated) {
            let log = DiagnosticLog.appGroupExtensionLog()
            let clock = ContinuousClock()
            let start = clock.now

            let parsed = MIMEParser().parse(rawData)
            // Read enabled detectors per scan: the settings suite lives in the
            // app group and the user may toggle detectors at any time. A suite
            // read is cheap, so there is no staleness to manage.
            let scanner = MessageScanner(
                detectors: MessageScanner.enabledDetectors(settings: Settings()))
            let verdict = scanner.scan(parsed: parsed)
            let plan = ActionPlan.make(
                verdict: verdict,
                junkMoveEnabled: Settings().junkMoveEnabled
            )

            if !verdict.findings.isEmpty {
                let record = FindingRecord.make(
                    raw: rawData,
                    parsed: parsed,
                    verdict: verdict,
                    subject: subject,
                    sender: sender,
                    receivedAt: receivedAt
                )
                if let store = FindingStore.appGroup() {
                    do {
                        try store.save(record)
                        store.prune(retentionDays: Settings().retentionDays)
                    } catch {
                        // No message content in logs — codes only.
                        log?.append(.error, code: "record-save-failed")
                    }
                } else {
                    log?.append(.error, code: "app-group-unavailable")
                }
            }

            let elapsed = start.duration(to: clock.now)
            let milliseconds = Double(elapsed.components.seconds) * 1000
                + Double(elapsed.components.attoseconds) / 1e15
            log?.append(
                milliseconds > 1000 ? .warn : .info,
                code: milliseconds > 1000 ? "scan-slow" : "scan-completed",
                detail: "duration_ms=\(Int(milliseconds)) findings=\(verdict.findings.count) diagnostics=\(verdict.diagnostics.count)"
            )

            completionHandler(Self.decision(for: plan))
        }
    }

    /// 1:1 translation from the tested `ActionPlan` to MailKit values.
    static func decision(for plan: ActionPlan) -> MEMessageActionDecision? {
        var actions: [MEMessageAction] = []
        switch plan.tint {
        case .red: actions.append(.setBackgroundColor(.red))
        case .orange: actions.append(.setBackgroundColor(.orange))
        case nil: break
        }
        if plan.flag { actions.append(.flag(.red)) }
        if plan.moveToJunk { actions.append(.moveToJunk) }
        return actions.isEmpty ? nil : .actions(actions)
    }
}
