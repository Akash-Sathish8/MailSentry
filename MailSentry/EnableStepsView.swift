import AppKit
import SwiftUI

/// The "how to enable in Mail" steps. Shared between the status banner's
/// "How to enable" action and onboarding screen 2 so the instructions live in
/// one place. Screenshots replace the SF Symbol placeholders during the
/// live-Mail verification pass.
struct EnableStepsView: View {
    @State private var openMailFailed = false

    var steps: [String] = [
        "Open Mail, then choose Mail ▸ Settings ▸ Extensions.",
        "Find MailSentry in the list and turn it on.",
        "Approve any permission prompt macOS shows.",
        "Send yourself a test message to confirm it works.",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(index + 1)")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(Color.accentColor, in: Circle())
                        .accessibilityHidden(true)
                    Text(step)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Step \(index + 1): \(step)")
            }
            Button {
                openMail()
            } label: {
                Label("Open Mail", systemImage: "envelope")
            }
            .padding(.top, 4)
            if openMailFailed {
                Text("Couldn't open Mail automatically — open Mail from your Dock or Applications folder, then choose Mail ▸ Settings ▸ Extensions.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Launches Mail directly by bundle ID. Opening a message:// URL instead
    /// fails with a user-facing MCMailErrorDomain alert on Macs where Mail has
    /// no accounts configured (e.g., App Review machines); a plain app launch
    /// just brings up Mail's account-setup assistant.
    private func openMail() {
        openMailFailed = false
        guard let mailURL = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "com.apple.mail")
        else {
            openMailFailed = true
            return
        }
        NSWorkspace.shared.openApplication(
            at: mailURL, configuration: NSWorkspace.OpenConfiguration()
        ) { _, error in
            if error != nil {
                DispatchQueue.main.async { openMailFailed = true }
            }
        }
    }
}
