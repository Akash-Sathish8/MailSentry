import AppKit
import SwiftUI

/// The "how to enable in Mail" steps. Shared between the status banner's
/// "How to enable" action and onboarding screen 2 so the instructions live in
/// one place. Screenshots replace the SF Symbol placeholders during the
/// live-Mail verification pass.
struct EnableStepsView: View {
    var steps: [String] = [
        "Open Mail, then choose Mail ▸ Settings ▸ Extensions.",
        "Find MailSentry in the list and turn it on.",
        "Approve any permission prompt macOS shows.",
        "Send yourself the test message (below) to confirm it works.",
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
                if let url = URL(string: "message://") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Label("Open Mail", systemImage: "envelope")
            }
            .padding(.top, 4)
        }
    }
}
