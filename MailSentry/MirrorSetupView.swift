import SwiftUI
import ServiceManagement
import GatewayCore

/// Safe Mailbox setup and status: destination account, agent-visibility
/// config, the enable switch (SMAppService registration), and the mirror's
/// cycle state — including `lastError`, the spec's app-visible halt channel.
struct MirrorSetupView: View {
    @State private var model = MirrorModel()
    @State private var aliasError: String?

    var body: some View {
        Form {
            if model.sourceMissing {
                Section {
                    Label {
                        Text("Set up the gateway mail account first — the mirror copies new mail from it into the safe mailbox.")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    .font(.callout)
                }
            }

            Section("Safe mailbox") {
                Text("The safe mailbox lives on this Mac. MailSentry stores sanitized copies of new inbox mail in it and serves them to agents on this Mac; agents never get credentials to your real mailbox, and the copies never leave your Mac. No extra account to create.")
                    .font(.caption).foregroundStyle(.secondary)
                if let status = model.statusMessage {
                    Text(status).font(.caption).textSelection(.enabled)
                }
            }

            Section("What agents can see") {
                LabeledFormField(
                    label: "Main address (defaults to your account address)",
                    placeholder: model.sourceAddress ?? "you@example.com",
                    text: $model.mainAddress)
                    .onChange(of: model.mainAddress) { _, _ in model.saveMainAddress() }
                Text("Only mail addressed to your main address is visible to agents. Mail to any other address — listed here or not — stays private. Listing aliases just labels the private counts below.")
                    .font(.caption).foregroundStyle(.secondary)

                ForEach(model.aliases, id: \.self) { alias in
                    HStack {
                        Text(alias)
                        Spacer()
                        Button {
                            model.removeAlias(alias)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove alias \(alias)")
                    }
                }
                HStack(spacing: 12) {
                    LabeledFormField(
                        label: "Add an alias", placeholder: "you+shopping@example.com",
                        text: $model.newAlias)
                    Button("Add") { aliasError = model.addAlias() }
                        .disabled(model.newAlias.isEmpty)
                }
                if let aliasError {
                    Text(aliasError).font(.caption).foregroundStyle(.orange)
                }
            }

            Section("Mirroring") {
                Toggle("Mirror new mail into the safe mailbox", isOn: Binding(
                    get: { model.enabled },
                    set: { model.setEnabled($0) }))
                    .disabled(!model.canEnable && !model.enabled)
                if !model.canEnable && !model.enabled {
                    Text("Set up the gateway mail account first — the mirror copies new mail from it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if model.registration == .requiresApproval {
                    HStack {
                        Text("Waiting for your approval in System Settings.")
                            .font(.caption).foregroundStyle(.orange)
                        Button("Open Login Items") { model.openLoginItems() }
                            .font(.caption)
                    }
                }
                Text("The mirror runs only while this Mac is on, logged in, and awake. New mail appears in the safe mailbox with up to a minute's delay. Only new INBOX mail is mirrored — not existing mail, other folders, or read/delete status, in either direction. Attachments, HTML formatting, and link destinations are removed. Mail without positive attribution to your main address (BCC'd mail, some mailing lists) stays private — agents may see less than your inbox, never more.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Status") {
                if let error = model.state?.lastError {
                    Label {
                        Text("Mirroring is stopped: \(error)")
                            .foregroundStyle(.red)
                    } icon: {
                        Image(systemName: "exclamationmark.octagon.fill")
                            .foregroundStyle(.red)
                    }
                    .font(.callout)
                    .accessibilityLabel("Mirroring is stopped: \(error)")
                }
                LabeledContent("Last cycle") {
                    if let last = model.state?.lastCycleAt {
                        Text(last, format: .relative(presentation: .named))
                    } else {
                        Text("Never")
                    }
                }
                LabeledContent("Mirrored") {
                    Text("\(model.state?.mirroredCount ?? 0) messages")
                }
                LabeledContent("Delivered as notice stubs") {
                    Text("\(model.state?.stubCount ?? 0)")
                }
                if let counts = model.state?.privateCounts, !counts.isEmpty {
                    ForEach(counts.sorted(by: { $0.key < $1.key }), id: \.key) { alias, count in
                        LabeledContent(
                            alias == "other" ? "Not attributed to your main address" : alias
                        ) {
                            Text("\(count) kept private")
                        }
                    }
                }
                Button("Refresh") { model.refresh() }
                    .font(.caption)
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refresh() }
    }
}
