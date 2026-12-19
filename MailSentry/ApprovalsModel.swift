import Foundation
import GatewayCore
import Observation
import UserNotifications

/// Read/decide side of the approval queue: watches the Actions directory for
/// gateway writes, surfaces pending actions, and posts a notification when a
/// new one arrives. Approve/deny are the ONLY transitions the app performs.
@Observable
final class ApprovalsModel {
    private(set) var pending: [PendingAction] = []
    private(set) var history: [PendingAction] = []
    var errorMessage: String?
    let queueAvailable: Bool

    private let queue: ApprovalQueue?
    private let unlocks = ActionUnlockStore.appGroup()
    /// The current "Allow agent actions" window, signed and unexpired.
    private(set) var unlock: ActionUnlock?
    private var watcher: DispatchSourceFileSystemObject?
    private var knownPendingIDs = Set<UUID>()

    init(queue: ApprovalQueue? = ApprovalQueue.appGroup()) {
        self.queue = queue
        self.queueAvailable = queue != nil
        reload(notify: false)
        startWatching()
    }

    func approve(_ action: PendingAction) {
        do {
            // Signed with the keychain key so the gateway can tell this
            // decision from a file written into the app group (D16).
            try queue?.approve(id: action.id, signer: try ActionSigningKey.loadOrCreate())
            errorMessage = nil
            // Execute the decision even when no MCP session is alive: fire a
            // one-shot executor sweep in the helper. The outcome lands in the
            // queue record, which the directory watcher already surfaces.
            Task { await HelperProcess.fire(mode: "executor-sweep") }
        } catch ApprovalQueue.QueueError.expiredBeforeDecision {
            errorMessage = "That request expired before you decided. Nothing was sent."
        } catch {
            errorMessage = "Could not record your decision: \(error.localizedDescription)"
        }
        reload(notify: false)
    }

    /// Lets connected agents request actions for a while (plan §3). Each
    /// request still waits for approval here.
    func allowActions(minutes: Int = ActionUnlock.defaultMinutes) {
        do {
            try unlocks?.grant(signer: try ActionSigningKey.loadOrCreate(), minutes: minutes)
            errorMessage = nil
        } catch {
            errorMessage = "Could not turn on agent actions: \(error.localizedDescription)"
        }
        refreshUnlock()
    }

    func stopActions() {
        unlocks?.revoke()
        refreshUnlock()
    }

    func refreshUnlock() {
        unlock = unlocks?.active(verifier: ActionSigningKey.load(), queue: queue)
        if unlock == nil, unlocks?.load() != nil {
            // Expired or used up: remove it so the file never outlives its use.
            unlocks?.revoke()
        }
    }

    func deny(_ action: PendingAction) {
        do {
            try queue?.deny(id: action.id)
            errorMessage = nil
        } catch {
            errorMessage = "Could not record your decision: \(error.localizedDescription)"
        }
        reload(notify: false)
    }

    func reload(notify: Bool = true) {
        refreshUnlock()
        guard let queue else { return }
        _ = queue.expireStale()
        queue.prune()
        let all = queue.loadAll()
        pending = all.filter { $0.status == .pending }
        history = all.filter { $0.status != .pending }

        let currentIDs = Set(pending.map(\.id))
        let fresh = currentIDs.subtracting(knownPendingIDs)
        knownPendingIDs = currentIDs
        if notify, !fresh.isEmpty {
            postNotification(count: fresh.count)
        }
    }

    private func postNotification(count: Int) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .badge]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = count == 1 ? "Agent action awaiting approval" : "\(count) agent actions awaiting approval"
            content.body = "An AI agent asked to act on your mailbox. Review it in MailSentry."
            center.add(UNNotificationRequest(
                identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    private func startWatching() {
        guard let queue else { return }
        // The directory may not exist yet on a fresh install — the gateway
        // creates it on first enqueue. Watching requires it now, or the first
        // action ever enqueued is invisible until a manual refresh (found
        // live 2026-08-26).
        try? FileManager.default.createDirectory(
            at: queue.directory, withIntermediateDirectories: true)
        let fd = open(queue.directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            // Same rebind-on-delete dance as FindingsModel: a deleted directory
            // leaves the fd pointing at an unlinked inode.
            if source.data.contains(.delete) || source.data.contains(.rename) {
                source.cancel()
                self.watcher = nil
                try? FileManager.default.createDirectory(
                    at: queue.directory, withIntermediateDirectories: true)
                self.reload()
                self.startWatching()
            } else {
                self.reload()
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }
}
