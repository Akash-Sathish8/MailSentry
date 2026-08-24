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
    let queueAvailable: Bool

    private let queue: ApprovalQueue?
    private var watcher: DispatchSourceFileSystemObject?
    private var knownPendingIDs = Set<UUID>()

    init(queue: ApprovalQueue? = ApprovalQueue.appGroup()) {
        self.queue = queue
        self.queueAvailable = queue != nil
        reload(notify: false)
        startWatching()
    }

    func approve(_ action: PendingAction) {
        try? queue?.approve(id: action.id)
        reload(notify: false)
    }

    func deny(_ action: PendingAction) {
        try? queue?.deny(id: action.id)
        reload(notify: false)
    }

    func reload(notify: Bool = true) {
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
