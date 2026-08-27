import Foundation
import GatepostCore
import Observation

/// Observable wrapper over `GatepostCore.Settings` (app-group UserDefaults).
/// `@AppStorage` can't express the app-group suite or the detectors' "unset =
/// enabled" rule, so this reads on init and writes through on every change. The
/// extension reads the suite fresh on each scan, so no push sync is needed.
@Observable
final class SettingsModel {
    struct DetectorInfo: Identifiable {
        let id: String
        let name: String
        let description: String
        let experimental: Bool
    }

    /// Retention choices offered in the UI. Store treats any positive day count
    /// uniformly; nil = keep forever.
    static let retentionChoices: [(label: String, days: Int?)] =
        [("7 days", 7), ("30 days", 30), ("Forever", nil)]

    static let detectors: [DetectorInfo] = [
        .init(id: "zero-width", name: "Invisible characters",
              description: "Runs of zero-width and other invisible code points, invisible characters woven between text, and directional-override characters.", experimental: false),
        .init(id: "hidden-css", name: "CSS-hidden text",
              description: "Text hidden with display:none, off-screen positioning, zero size, or clipped to nothing.", experimental: false),
        .init(id: "html-comment", name: "Hidden HTML comment",
              description: "HTML comments containing instruction-length natural language.", experimental: false),
        .init(id: "hidden-attribute", name: "Hidden attribute text",
              description: "Abnormally long alt, title, or aria-label values.", experimental: false),
        .init(id: "instruction-heuristic", name: "AI-directed phrasing",
              description: "Pattern match for prompt-injection phrasing in visible text.", experimental: true),
    ]

    private let settings: Settings

    var junkMoveEnabled: Bool {
        didSet { settings.setJunkMoveEnabled(junkMoveEnabled) }
    }
    var retentionDays: Int? {
        didSet { settings.setRetentionDays(retentionDays) }
    }
    var gatewayActionExpiryMinutes: Int {
        didSet { settings.setGatewayActionExpiryMinutes(gatewayActionExpiryMinutes) }
    }
    var gatewaySendPerHour: Int {
        didSet { settings.setGatewaySendPerHour(gatewaySendPerHour) }
    }
    private(set) var detectorEnabled: [String: Bool]

    init(settings: Settings = Settings()) {
        self.settings = settings
        self.junkMoveEnabled = settings.junkMoveEnabled
        self.retentionDays = settings.retentionDays
        self.gatewayActionExpiryMinutes = settings.gatewayActionExpiryMinutes
        self.gatewaySendPerHour = settings.gatewaySendPerHour
        self.detectorEnabled = Dictionary(
            uniqueKeysWithValues: Self.detectors.map { ($0.id, settings.isDetectorEnabled($0.id)) })
    }

    func isEnabled(_ id: String) -> Bool { detectorEnabled[id] ?? true }

    func setEnabled(_ id: String, _ enabled: Bool) {
        detectorEnabled[id] = enabled
        settings.setDetectorEnabled(id, enabled)
    }
}
