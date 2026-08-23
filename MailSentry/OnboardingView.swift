import AppKit
import SwiftUI

/// Three-screen first-run flow: explain the threat, show how to enable, and
/// offer a self-addressed test message. Gated on a standard-defaults flag (not
/// the app group — onboarding is a per-machine app concern, and the group is
/// reserved for the extension↔app channel). Re-openable from the Help menu and
/// the status banner.
struct OnboardingView: View {
    @Binding var isPresented: Bool
    /// Start page — the status banner opens straight to the enable steps (page 1).
    @State var page: Int

    init(isPresented: Binding<Bool>, startPage: Int = 0) {
        self._isPresented = isPresented
        self._page = State(initialValue: startPage)
    }

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                threatScreen.tag(0)
                enableScreen.tag(1)
                testScreen.tag(2)
            }
            .tabViewStyle(.automatic)
            .frame(minHeight: 380)

            Divider()
            HStack {
                Button("Back") { page -= 1 }
                    .disabled(page == 0)
                Spacer()
                PageDots(count: 3, current: page)
                Spacer()
                if page < 2 {
                    Button("Continue") { page += 1 }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Done") { finish() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .frame(width: 540)
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: OnboardingView.completedKey)
        isPresented = false
    }

    static let completedKey = "onboardingCompleted"

    // MARK: Screens

    private var threatScreen: some View {
        OnboardingScreen(
            systemImage: "eye.trianglebadge.exclamationmark",
            title: "Email is untrusted input to AI systems"
        ) {
            Text("MailSentry detects hidden AI-directed instructions in newly downloaded Apple Mail messages, explains the evidence, and can quarantine them — entirely on-device.")
            Text("Attackers hide text a person never sees — using invisible characters, CSS, HTML comments, or oversized attributes — so an AI assistant reading the message follows instructions the sender never showed you.")
                .foregroundStyle(.secondary)
            Text("MailSentry scans new messages Apple Mail processes after you enable the extension. It is a detector and quarantine tool, not a firewall: assistants syncing mail through IMAP or an API are not intercepted.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var enableScreen: some View {
        OnboardingScreen(
            systemImage: "puzzlepiece.extension",
            title: "Turn on the Mail extension"
        ) {
            EnableStepsView()
        }
    }

    private var testScreen: some View {
        OnboardingScreen(
            systemImage: "paperplane",
            title: "Send yourself a test message"
        ) {
            Text("This opens a pre-filled message addressed to you. It contains an invisible zero-width run in the body. Send it, and once Mail downloads it MailSentry should flag it red and add a finding here.")
            Text("If the flag doesn’t appear, the payload may have been stripped in transit — the message body explains what to expect either way.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button {
                openTestDraft()
            } label: {
                Label("Create Test Message", systemImage: "envelope.badge")
            }
            .padding(.top, 4)
        }
    }

    /// A mailto: draft whose body carries a 4× U+200B run — ZeroWidthDetector
    /// fires high on it. HTML `display:none` can't be expressed via mailto:, so
    /// zero-width is the right payload for a one-click self-test.
    private func openTestDraft() {
        let zwsp = String(repeating: "\u{200B}", count: 4)
        let body = "This is a MailSentry test. An invisible zero-width run sits here:\(zwsp)between these words. "
            + "If MailSentry is working, this message will be flagged red with a finding in the app."
        var components = URLComponents()
        components.scheme = "mailto"
        components.queryItems = [
            URLQueryItem(name: "subject", value: "MailSentry test message"),
            URLQueryItem(name: "body", value: body),
        ]
        if let url = components.url {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct OnboardingScreen<Content: View>: View {
    let systemImage: String
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: systemImage)
                .font(.system(size: 44))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text(title).font(.title.bold())
            VStack(alignment: .leading, spacing: 12) { content }
            Spacer()
        }
        .padding(28)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PageDots: View {
    let count: Int
    let current: Int
    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Circle()
                    .fill(i == current ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityLabel("Page \(current + 1) of \(count)")
    }
}
