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
                Text("Move messages with a high-confidence finding to Junk. Best-effort — this does not block other apps from reading your mail.")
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
        Form {
            Section("Agent action policy") {
                Text("Every action an AI agent requests through the gateway — sending, moving, marking, flagging — requires your approval. Sending always requires approval; that is not configurable.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Unapproved actions expire after", selection: $model.gatewayActionExpiryMinutes) {
                    Text("5 minutes").tag(5)
                    Text("15 minutes").tag(15)
                    Text("30 minutes").tag(30)
                    Text("1 hour").tag(60)
                }
                Picker("Send limit (even with approval)", selection: $model.gatewaySendPerHour) {
                    Text("5 per hour").tag(5)
                    Text("10 per hour").tag(10)
                    Text("20 per hour").tag(20)
                }
            }
            Section {
                Text("These settings apply only to agents configured to use the MailSentry gateway. Agents holding their own mail credentials are outside its control.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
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
                                 ? "\(detector.description) Known to be unreliable — a low-confidence hint only."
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
                group("What it does not do", [
                    "It is not a firewall. Assistants that sync mail over IMAP or an API are not intercepted — they read mail independently of Apple Mail.",
                    "It does not scan your existing inbox — Mail exposes no way to enumerate old messages.",
                    "It does not open attachments, and it records encrypted messages as not analyzable.",
                    "Quarantine is best-effort: moving a message to Junk does not block anything from reading it.",
                ])
                group("Your data", [
                    "Nothing leaves your device. There is no analytics and the extension has no network access.",
                    "Only short, sanitized evidence excerpts are stored — never full message bodies — and you control how long they are kept.",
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
