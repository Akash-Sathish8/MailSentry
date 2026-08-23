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

    init(logsDirectory: URL? = AppGroup.logsDirectory) {
        self.logsDirectory = logsDirectory
        if let logsDirectory {
            try? FileManager.default.createDirectory(
                at: logsDirectory, withIntermediateDirectories: true)
        }
        reload()
        startWatching()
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
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }
}
