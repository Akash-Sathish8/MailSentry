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
    @State private var revealed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Group {
                    if secure && !revealed {
                        SecureField("", text: $text, prompt: Text(placeholder))
                    } else {
                        TextField("", text: $text, prompt: Text(placeholder))
                    }
                }
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .autocorrectionDisabled()
                .accessibilityLabel(label)
                if secure {
                    Button {
                        revealed.toggle()
                    } label: {
                        Image(systemName: revealed ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(revealed ? "Hide \(label.lowercased())" : "Show \(label.lowercased())")
                }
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

    /// Fire-and-forget helper launch (e.g. an executor sweep after an
    /// approval): write the request, launch, don't wait. The outcome surfaces
    /// through the queue records the app already watches.
    static func fire(mode: String) async {
        guard let dir = AppGroup.gatewayDirectory else { return }
        let request: [String: Any] = [
            "mode": mode,
            "token": UUID().uuidString,
            "requestedAt": Date().timeIntervalSince1970,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: request),
              (try? data.write(
                  to: dir.appendingPathComponent("check-request.json"),
                  options: .atomic)) != nil
        else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.createsNewApplicationInstance = true
        try? await NSWorkspace.shared.openApplication(
            at: helperAppURL, configuration: configuration)
    }

    /// Runs the helper check named by `arguments`, returns its result JSON as
    /// a string dictionary; ["launch-error": …] when the helper could not be
    /// launched, nil when no result arrived within 30 seconds.
    ///
    /// LaunchServices strips a sandboxed caller's launch arguments, so the
    /// request travels as a file in the app group and the helper claims it at
    /// startup (with a stdin guard so MCP-client launches are never hijacked).
    static func check(arguments: [String]) async -> [String: String]? {
        guard let dir = AppGroup.gatewayDirectory else { return nil }
        let token = UUID().uuidString
        let resultURL = dir.appendingPathComponent("check-result.json")
        let requestURL = dir.appendingPathComponent("check-request.json")
        try? FileManager.default.removeItem(at: resultURL)
        let request: [String: Any] = [
            "mode": arguments.contains("--check-local") ? "check-local" : "check",
            "token": token,
            "requestedAt": Date().timeIntervalSince1970,
        ]
        guard let requestData = try? JSONSerialization.data(withJSONObject: request),
              (try? requestData.write(to: requestURL, options: .atomic)) != nil else {
            return nil
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.createsNewApplicationInstance = true
        do {
            try await NSWorkspace.shared.openApplication(
                at: helperAppURL, configuration: configuration)
        } catch {
            try? FileManager.default.removeItem(at: requestURL)
            return ["launch-error": error.localizedDescription]
        }

        for _ in 0..<120 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if let data = try? Data(contentsOf: resultURL),
               let result = try? JSONSerialization.jsonObject(with: data) as? [String: String],
               result["token"] == token {
                try? FileManager.default.removeItem(at: resultURL)
                return result
            }
        }
        try? FileManager.default.removeItem(at: requestURL)
        return nil
    }
}
