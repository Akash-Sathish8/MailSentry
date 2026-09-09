import AppKit
import SwiftUI

/// Four-screen first-run flow: explain the threat, show how to enable, offer
/// a self-addressed test message, and introduce the agent side (gateway,
/// Safe Mailbox, alias privacy) in one closing screen (fourth screen added by
/// owner decision 2026-08-25; supersedes the original three-screen spec).
/// Gated on a standard-defaults flag (not
/// the app group — onboarding is a per-machine app concern, and the group is
/// reserved for the extension↔app channel). Re-openable from the Help menu and
/// the status banner.
struct OnboardingView: View {
    @Binding var isPresented: Bool
    /// Start page — the status banner opens straight to the enable steps (page 1).
    @State var page: Int
    @State private var testDraftFailed = false

    init(isPresented: Binding<Bool>, startPage: Int = 0) {
        self._isPresented = isPresented
        self._page = State(initialValue: startPage)
    }

    var body: some View {
        VStack(spacing: 0) {
            // A content swap, not TabView: the automatic macOS style inserts
            // an unlabeled segmented picker above the pages, redundant with
            // the footer dots.
            Group {
                if page == 0 {
                    threatScreen
                } else if page == 1 {
                    enableScreen
                } else if page == 2 {
                    testScreen
                } else {
                    agentScreen
                }
            }
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.18), value: page)
            .frame(minHeight: 380)

            Divider()
            HStack {
                Button("Back") { page -= 1 }
                    .disabled(page == 0)
                Spacer()
                PageDots(count: 4, current: page)
                Spacer()
                if page < 3 {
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
            hero: EyeHero(),
            title: "Email is untrusted input to AI systems"
        ) {
            Text("MailSentry detects hidden AI-directed instructions in newly downloaded Apple Mail messages, explains the evidence, and can quarantine them, on-device.")
            OnboardingBullet(
                systemImage: "eye.slash",
                text: "Attackers hide instructions where only an AI will read them: invisible characters, CSS, HTML comments.")
            OnboardingBullet(
                systemImage: "magnifyingglass",
                text: "Scans new messages Apple Mail processes after you enable it.")
            OnboardingBullet(
                systemImage: "info",
                text: "A detector, not a firewall.")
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
            OnboardingBullet(
                systemImage: "square.and.pencil",
                text: "Opens a pre-filled draft with an invisible payload — address it to yourself.")
            OnboardingBullet(
                systemImage: "flag",
                text: "Send it: when Mail downloads it, MailSentry flags it red and adds a finding here.")
            OnboardingBullet(
                systemImage: "questionmark",
                text: "No flag? The payload may have been stripped in transit; the message body explains.")
            Button {
                openTestDraft()
            } label: {
                Label("Create Test Message", systemImage: "envelope.badge")
            }
            .padding(.top, 4)
            Text("Requires a mail account set up in Mail — you can skip this step and try it later.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if testDraftFailed {
                Text("Couldn't open a draft. Copy the test text instead, paste it into a new message in Mail, and send it to yourself.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Copy Test Text") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Self.testBody, forType: .string)
                }
            }
        }
    }

    private var agentScreen: some View {
        OnboardingScreen(
            systemImage: "lock.shield",
            title: "Connect AI tools, safely"
        ) {
            OnboardingBullet(
                systemImage: "link",
                text: "Connect Claude Desktop, or any MCP agent, to the built-in MCP server. No mailbox password shared.")
            OnboardingBullet(
                systemImage: "checkmark",
                text: "Hidden content is removed, and every send or move needs your approval.")
            OnboardingBullet(
                systemImage: "tray",
                text: "Safe Mailbox: sanitized copies of new mail on your Mac, readable by any agent over a local-only connection.")
            OnboardingBullet(
                systemImage: "at",
                text: "Aliases like you+banking@gmail.com stay private automatically. Set up both in Settings.")
        }
    }

    /// The test payload body: a 4× U+200B run — ZeroWidthDetector fires high
    /// on it. HTML `display:none` can't be expressed via mailto:, so
    /// zero-width is the right payload for a one-click self-test.
    private static let testBody: String = {
        let zwsp = String(repeating: "\u{200B}", count: 4)
        return "This is a MailSentry test. An invisible zero-width run sits here:\(zwsp)between these words. "
            + "If MailSentry is working, this message will be flagged red with a finding in the app."
    }()

    private func openTestDraft() {
        var components = URLComponents()
        components.scheme = "mailto"
        components.queryItems = [
            URLQueryItem(name: "subject", value: "MailSentry test message"),
            URLQueryItem(name: "body", value: Self.testBody),
        ]
        guard let url = components.url, NSWorkspace.shared.open(url) else {
            testDraftFailed = true
            return
        }
        testDraftFailed = false
    }
}

private struct OnboardingScreen<Content: View>: View {
    let hero: AnyView
    let title: String
    @ViewBuilder var content: Content

    init(systemImage: String, title: String, @ViewBuilder content: () -> Content) {
        self.hero = AnyView(HeroIcon(systemImage: systemImage))
        self.title = title
        self.content = content()
    }

    init(hero: some View, title: String, @ViewBuilder content: () -> Content) {
        self.hero = AnyView(hero)
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            hero
            Text(title).font(.title.bold())
            VStack(alignment: .leading, spacing: 12) { content }
        }
        .padding(28)
        // Center the block vertically: shorter pages split the leftover height
        // above and below instead of pooling it under the last bullet.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// The threat slide's hero: a hand-drawn eye (echoing
/// eye.trianglebadge.exclamationmark, whose glyph can't move its pupil) that
/// occasionally blinks and glances aside, on randomized 4-7 s intervals.
/// Still under Reduce Motion; the pop-in remains.
private struct EyeHero: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var pupilOffset: CGFloat = 0
    @State private var lidClosed = false

    private var gradient: LinearGradient {
        LinearGradient(
            colors: [Color.accentColor, Color.accentColor.opacity(0.55)],
            startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                EyeOutline().stroke(gradient, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                Circle()
                    .stroke(gradient, lineWidth: 4)
                    .frame(width: 21, height: 21)
                    .offset(x: pupilOffset)
                Circle()
                    .fill(gradient)
                    .frame(width: 8, height: 8)
                    .offset(x: pupilOffset)
            }
            .frame(width: 62, height: 40)
            .scaleEffect(y: lidClosed ? 0.06 : 1)
            .padding([.trailing, .bottom], 8)

            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(gradient)
        }
        .shadow(color: Color.accentColor.opacity(0.35), radius: 10, y: 6)
        .scaleEffect(appeared ? 1 : 0.6, anchor: .bottomLeading)
        .opacity(appeared ? 1 : 0)
        .onAppear { withAnimation(.spring(duration: 0.5, bounce: 0.4)) { appeared = true } }
        .task { await idle() }
        .accessibilityHidden(true)
    }

    private func idle() async {
        guard !reduceMotion else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(Double.random(in: 4...7)))
            withAnimation(.easeIn(duration: 0.09)) { lidClosed = true }
            try? await Task.sleep(for: .milliseconds(130))
            withAnimation(.easeOut(duration: 0.12)) { lidClosed = false }
            try? await Task.sleep(for: .seconds(Double.random(in: 1.5...3)))
            withAnimation(.easeInOut(duration: 0.35)) {
                pupilOffset = Bool.random() ? 7 : -7
            }
            try? await Task.sleep(for: .seconds(Double.random(in: 1...2)))
            withAnimation(.easeInOut(duration: 0.35)) { pupilOffset = 0 }
        }
    }
}

/// The almond eye outline, drawn edge to edge in its rect.
private struct EyeOutline: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.midY),
            control: CGPoint(x: rect.midX, y: rect.minY - rect.height * 0.5))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.midY),
            control: CGPoint(x: rect.midX, y: rect.maxY + rect.height * 0.5))
        return path
    }
}

/// The slide's hero symbol with a dimensional idle: perspective tilt, a slow
/// float, and a glow shadow that tracks the motion, after a spring pop-in.
/// Under Reduce Motion the idle stops at a static tilt; the pop-in remains.
private struct HeroIcon: View {
    let systemImage: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var idling = false
    @State private var appeared = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 46, weight: .medium))
            .foregroundStyle(
                LinearGradient(
                    colors: [Color.accentColor, Color.accentColor.opacity(0.55)],
                    startPoint: .top, endPoint: .bottom))
            .shadow(
                color: Color.accentColor.opacity(0.35),
                radius: idling ? 16 : 8, y: idling ? 12 : 5)
            .rotation3DEffect(.degrees(idling ? 9 : -9), axis: (x: 0.15, y: 1, z: 0))
            .offset(y: idling ? -4 : 2)
            .scaleEffect(appeared ? 1 : 0.6, anchor: .bottomLeading)
            .opacity(appeared ? 1 : 0)
            .onAppear {
                withAnimation(.spring(duration: 0.5, bounce: 0.4)) { appeared = true }
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 2.8).repeatForever(autoreverses: true)) {
                    idling = true
                }
            }
            .accessibilityHidden(true)
    }
}

/// A bullet row in the EnableStepsView visual language: same accent circle
/// badge and row geometry, an SF Symbol standing in for the step number.
private struct OnboardingBullet: View {
    let systemImage: String
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(Image(systemName: systemImage))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Color.accentColor, in: Circle())
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
    }
}

private struct PageDots: View {
    let count: Int
    let current: Int
    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i == current ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: i == current ? 18 : 7, height: 7)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: current)
        .accessibilityLabel("Page \(current + 1) of \(count)")
    }
}
