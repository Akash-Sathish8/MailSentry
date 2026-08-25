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
enum HelperProcess {
    static var helperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent(
            "Contents/Helpers/MailSentryGateway.app/Contents/MacOS/MailSentryGateway")
    }

    /// Runs the helper with `arguments`, returns its stdout JSON as a string
    /// dictionary, or nil when it produced none.
    static func check(arguments: [String]) async -> [String: String]? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = helperURL
                process.arguments = arguments
                let stdout = Pipe()
                process.standardOutput = stdout
                // Discard stderr instead of piping it: an unread pipe fills
                // and deadlocks a chatty child. Read stdout to EOF before
                // waiting for exit for the same reason.
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    let data = stdout.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    continuation.resume(
                        returning: try? JSONSerialization.jsonObject(with: data) as? [String: String])
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
