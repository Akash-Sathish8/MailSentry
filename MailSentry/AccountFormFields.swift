import AppKit
import GatepostCore
import SwiftUI

/// Label above a bordered, left-aligned field: unmistakably a place to type
/// (owner feedback 2026-08-24 — the trailing-aligned System Settings field
/// style read as "not editable" in practice).
///
/// The field's title is EMPTY on purpose: in a grouped form, macOS renders a
/// TextField's title as a leading row label and shoves the editable box
/// trailing with right-aligned text. Passing the placeholder via `prompt`
/// with `labelsHidden()` keeps one full-width field that types left-to-right
/// from the left edge.
struct LabeledFormField: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    var secure = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            if secure {
                SecureField("", text: $text, prompt: Text(placeholder))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .autocorrectionDisabled()
                    .accessibilityLabel(label)
            } else {
                TextField("", text: $text, prompt: Text(placeholder))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .autocorrectionDisabled()
                    .accessibilityLabel(label)
            }
        }
        .padding(.vertical, 2)
    }
}

/// One-shot helper invocations for settings screens. The helper owns the
/// sockets; the app never needs a network entitlement.
///
/// Launch goes through LaunchServices, NOT Process: a sandboxed app cannot
/// posix_spawn a child that needs its own sandbox container — libsecinit
/// traps at exec (found live 2026-08-26; the G1 probe only covered
/// unsandboxed parents). With launchd as the parent the helper gets its own
/// container, same as the Claude Desktop and launchd paths, and the result
/// comes back through the app group with a token for correlation.
enum HelperProcess {
    static var helperAppURL: URL {
        Bundle.main.bundleURL.appendingPathComponent(
            "Contents/Helpers/MailSentryGateway.app")
    }

    /// Runs the helper with `arguments`, returns its result JSON as a string
    /// dictionary, or nil when none arrived within 30 seconds.
    static func check(arguments: [String]) async -> [String: String]? {
        guard let dir = AppGroup.gatewayDirectory else { return nil }
        let token = UUID().uuidString
        let resultURL = dir.appendingPathComponent("check-result.json")
        try? FileManager.default.removeItem(at: resultURL)

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments + ["--result-token", token]
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.createsNewApplicationInstance = true
        // Ignore launch errors: LaunchServices can report a registration
        // timeout for a short-lived non-NSApplication binary that already ran
        // to completion. The result file is the source of truth either way.
        try? await NSWorkspace.shared.openApplication(
            at: helperAppURL, configuration: configuration)

        for _ in 0..<120 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if let data = try? Data(contentsOf: resultURL),
               let result = try? JSONSerialization.jsonObject(with: data) as? [String: String],
               result["token"] == token {
                try? FileManager.default.removeItem(at: resultURL)
                return result
            }
        }
        return nil
    }
}
