import Foundation
import GatepostCore
import Observation

/// Extension status derived from activity, not from any enablement API (MailKit
/// exposes none). Two honest states: `active` once the extension has scanned at
/// least once, `waiting` before that — which doubles as the "maybe not enabled
/// yet, here's how" prompt. Never an error state just because no mail arrived.
@Observable
final class StatusModel {
    enum State: Equatable {
        case active(lastScan: Date)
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
    }

    func reload() {
        if let date = ExtensionActivity.lastScanFromAppGroup() {
            state = .active(lastScan: date)
        } else {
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
