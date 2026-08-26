import GatepostCore
import SwiftUI

struct SettingsView: View {
    @State private var model = SettingsModel()

    var body: some View {
        TabView {
            GeneralSettingsTab(model: model)
                .tabItem { Label("General", systemImage: "gearshape") }
            DetectorSettingsTab(model: model)
                .tabItem { Label("Detectors", systemImage: "shield.lefthalf.filled") }
            GatewaySettingsTab(model: model)
                .tabItem { Label("Gateway", systemImage: "point.3.connected.trianglepath.dotted") }
            MirrorSetupView()
                .tabItem { Label("Safe Mailbox", systemImage: "tray.and.arrow.down") }
            ThreatModelTab()
                .tabItem { Label("Threat Model", systemImage: "text.book.closed") }
        }
        .frame(width: 520, height: 460)
    }
}

private struct GeneralSettingsTab: View {
    @Bindable var model: SettingsModel
    @State private var confirmErase = false
    @State private var eraseError: String?

    private var retentionSelection: Binding<Int> {
        Binding(
            get: { model.retentionDays ?? 0 },
            set: { model.retentionDays = $0 == 0 ? nil : $0 })
    }

    var body: some View {
        Form {
            Section {
                Toggle("Automatic quarantine", isOn: $model.junkMoveEnabled)
                Text("Move messages with a high-confidence finding to Junk. Best-effort: this does not block other apps from reading your mail.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("History") {
                Picker("Keep findings for", selection: retentionSelection) {
                    ForEach(SettingsModel.retentionChoices, id: \.days) { choice in
                        Text(choice.label).tag(choice.days ?? 0)
                    }
                }
                Button("Erase All History", role: .destructive) { confirmErase = true }
                if let eraseError {
                    Text(eraseError).font(.caption).foregroundStyle(.red)
                }
            }
            Section("About") {
                Link("Privacy Policy",
                     destination: URL(string: "https://akash-sathish8.github.io/MailSentry/privacy.html")!)
                Link("Support",
                     destination: URL(string: "https://github.com/Akash-Sathish8/MailSentry/issues")!)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Erase all stored findings?", isPresented: $confirmErase, titleVisibility: .visible
        ) {
            Button("Erase All History", role: .destructive, action: erase)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes every stored finding and its evidence. It cannot be undone.")
        }
    }

    private func erase() {
        do {
            try FindingStore.appGroup()?.deleteAll()
            eraseError = nil
        } catch {
            eraseError = "Could not erase history. Try again."
        }
    }
}

private struct GatewaySettingsTab: View {
    @Bindable var model: SettingsModel

    var body: some View {
        GatewaySetupView(model: model)
    }
}

private struct DetectorSettingsTab: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section {
                ForEach(SettingsModel.detectors) { detector in
                    Toggle(isOn: Binding(
                        get: { model.isEnabled(detector.id) },
                        set: { model.setEnabled(detector.id, $0) })
                    ) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(detector.name)
                                if detector.experimental {
                                    Text("Experimental")
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(Color.orange.opacity(0.2), in: Capsule())
                                }
                            }
                            Text(detector.experimental
                                 ? "\(detector.description) Known to be unreliable; a low-confidence hint only."
                                 : detector.description)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Turn individual detectors on or off. New messages are scanned with whatever is enabled here.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct ThreatModelTab: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                group("What MailSentry does", [
                    "Scans new messages Apple Mail processes after you enable the extension.",
                    "Detects hidden text and AI-directed instructions: invisible characters, CSS-hidden text, instruction-length HTML comments, oversized attributes, and prompt-injection phrasing.",
                    "Shows the evidence for each finding and can move high-confidence messages to Junk.",
                    "Runs entirely on your device.",
                ])
                group("The agent gateway", [
                    "AI agents you connect through the MailSentry gateway read mail with hidden content already removed, and every mailbox action they request waits for your explicit approval.",
                    "Outgoing mail an agent asks to send is scanned too: hidden payloads are denied automatically, and sends are rate-limited even with approval.",
                    "This protection covers only agents configured to use the gateway. An agent holding its own mail credentials reads your mail directly, outside MailSentry's control.",
                ])
                group("The safe mailbox", [
                    "The safe mailbox holds sanitized copies of new inbox mail on this Mac and serves them to agents over a local-only connection (127.0.0.1). There is no account to create, and agents holding its credentials can never read your real mailbox.",
                    "Sanitized copies never leave your Mac. MailSentry operates no servers and receives nothing.",
                    "The safe mailbox is read-only for agents: they cannot send, delete, or change anything through it. Mailbox actions and sending go through the gateway's approvals.",
                    "Agents can read the safe mailbox only while this Mac is on and awake.",
                    "Sanitized does not mean trustworthy: hidden-text tricks are removed, but instructions written in visible text pass through.",
                    "Agent visibility is default-private: only mail positively attributed to your main address is mirrored or returned by gateway reads. Agents may see less than your inbox, never more.",
                ])
                group("What it does not do", [
                    "The Mail extension is not a firewall. Assistants that sync mail over IMAP or an API with their own credentials are not intercepted; only agents routed through the gateway are.",
                    "It does not scan your existing inbox; Mail exposes no way to enumerate old messages.",
                    "It does not open attachments, and it records encrypted messages as not analyzable.",
                    "Quarantine is best-effort: moving a message to Junk does not block anything from reading it.",
                ])
                group("Your data", [
                    "Nothing ever reaches the developer: no analytics, no accounts, no servers, and the Mail extension has no network access at all.",
                    "The gateway and mirror connect only to your own mail provider, with credentials stored only in your keychain. Safe-mailbox copies are stored on this Mac and served only over a connection that never leaves it.",
                    "Only short, sanitized evidence excerpts are stored on this Mac, never full message bodies, and you control how long they are kept.",
                ])
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func group(_ title: String, _ points: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            ForEach(points, id: \.self) { point in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("•").foregroundStyle(.secondary)
                    Text(point).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
