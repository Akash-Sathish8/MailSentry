import Foundation
import GatepostCore
import Observation

/// Read-side of the app group: loads records, watches the findings directory
/// for extension writes, prunes per the retention setting on launch. No
/// analysis logic lives here — the app only displays what the extension stored.
@Observable
final class FindingsModel {
    private(set) var records: [FindingRecord] = []
    /// False only when the app-group container cannot be resolved (e.g. the
    /// build is unsigned/misprovisioned) — the UI explains instead of erroring.
    let storeAvailable: Bool

    private let store: FindingStore?
    private var watcher: DispatchSourceFileSystemObject?

    init(store: FindingStore? = FindingStore.appGroup()) {
        self.store = store
        self.storeAvailable = store != nil
        if let store {
            // Ensure the directory exists so watching works before the first
            // finding ever arrives.
            try? FileManager.default.createDirectory(
                at: store.directory, withIntermediateDirectories: true)
            store.prune(retentionDays: Settings().retentionDays)
        }
        // The agent store follows the same retention, enforced at launch as
        // well as on every extension write.
        MessageStore.appGroup()?.prune(retentionDays: Settings().retentionDays)
        reload()
        startWatching()
    }

    func reload() {
        records = store?.loadAll() ?? []
    }

    private func startWatching() {
        guard let store else { return }
        let fd = open(store.directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            // "Erase all history" deletes the directory itself; the held fd then
            // points at an unlinked inode and would never fire again. On a
            // delete/rename, rebind to the freshly recreated directory instead of
            // going silent until relaunch.
            if source.data.contains(.delete) || source.data.contains(.rename) {
                source.cancel()
                self.watcher = nil
                try? FileManager.default.createDirectory(
                    at: store.directory, withIntermediateDirectories: true)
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

/// Display strings for detector identifiers — UI copy only, never logic.
enum DetectorDisplay {
    static func name(for id: String) -> String {
        switch id {
        case "zero-width": return "Invisible characters"
        case "hidden-css": return "CSS-hidden text"
        case "html-comment": return "Hidden HTML comment"
        case "hidden-attribute": return "Hidden attribute text"
        case "instruction-heuristic": return "AI-directed phrasing"
        case SemanticPolicy.detectorID: return "On-device check"
        default: return id
        }
    }

    static func explanation(for confidence: Confidence) -> String {
        switch confidence {
        case .high:
            return "Strong indicator: this pattern has no ordinary use in email."
        case .medium:
            return "Possible indicator: this pattern has some legitimate uses."
        case .experimental:
            return "Experimental hint: this check is known to be unreliable."
        }
    }
}
