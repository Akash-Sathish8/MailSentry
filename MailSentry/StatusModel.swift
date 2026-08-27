import AppKit
import Foundation
import GatepostCore
import Observation

/// Extension status derived from activity, not from any enablement API (MailKit
/// exposes none). Three honest states: `active` once the extension has scanned
/// at least once, `mailNotRunning` when Mail is closed (scanning only happens
/// for messages Mail processes while running — the "why no scans since
/// yesterday" confusion, found live 2026-08-26), and `waiting` before the
/// first scan ever. Never an error state just because no mail arrived.
@Observable
final class StatusModel {
    enum State: Equatable {
        case active(lastScan: Date)
        case mailNotRunning(lastScan: Date)
        case waiting
    }

    private(set) var state: State = .waiting
    private let logsDirectory: URL?
    private var watcher: DispatchSourceFileSystemObject?
    private var fileWatcher: DispatchSourceFileSystemObject?

    init(logsDirectory: URL? = AppGroup.logsDirectory) {
        self.logsDirectory = logsDirectory
        if let logsDirectory {
            try? FileManager.default.createDirectory(
                at: logsDirectory, withIntermediateDirectories: true)
        }
        reload()
        startWatching()
        startWatchingLogFile()
        // Event-driven, no polling: flip the state the moment Mail launches
        // or quits. The first post-relaunch scan also flips it via the
        // extension.log watcher.
        for name in [NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication
                if app?.bundleIdentifier == "com.apple.mail" {
                    MainActor.assumeIsolated { self?.reload() }
                }
            }
        }
    }

    func reload() {
        let mailRunning = !NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.apple.mail").isEmpty
        if let date = ExtensionActivity.lastScanFromAppGroup() {
            state = mailRunning ? .active(lastScan: date) : .mailNotRunning(lastScan: date)
        } else {
            // Before the first scan ever, the enable-steps prompt matters
            // more than Mail's run state.
            state = .waiting
        }
    }

    private func startWatching() {
        guard let logsDirectory else { return }
        let fd = open(logsDirectory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            // Mirror the findings watcher: rebind if the directory is replaced.
            if source.data.contains(.delete) || source.data.contains(.rename) {
                source.cancel()
                self.watcher = nil
                try? FileManager.default.createDirectory(
                    at: logsDirectory, withIntermediateDirectories: true)
                self.reload()
                self.startWatching()
            } else {
                self.reload()
            }
            // A directory event may mean the log file just appeared.
            self.startWatchingLogFile()
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    /// Directory vnode events fire on entry changes, not on appends to an
    /// existing file — and the extension appends `extension.log` in place, so
    /// without a file-level watch "last scan" would freeze after the first
    /// message until the log rotates.
    private func startWatchingLogFile() {
        guard fileWatcher == nil, let logsDirectory else { return }
        let fileURL = logsDirectory.appendingPathComponent("extension.log")
        let fd = open(fileURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            if source.data.contains(.delete) || source.data.contains(.rename) {
                // Rotation replaced the inode; watch the new file when the
                // directory event announces it.
                source.cancel()
                self.fileWatcher = nil
                self.reload()
                self.startWatchingLogFile()
            } else {
                self.reload()
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        fileWatcher = source
    }
}
