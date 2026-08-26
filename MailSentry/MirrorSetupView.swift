import SwiftUI
import ServiceManagement
import GatewayCore

/// Safe Mailbox setup and status: destination account, agent-visibility
/// config, the enable switch (SMAppService registration), and the mirror's
/// cycle state — including `lastError`, the spec's app-visible halt channel.
struct MirrorSetupView: View {
    @State private var model = MirrorModel()
    @State private var aliasError: String?
    @State private var passwordRevealed = false

    var body: some View {
        Form {
            if model.sourceMissing {
                Section {
                    Label {
                        Text("Set up the gateway mail account first. The mirror copies new mail from it into the safe mailbox.")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    .font(.callout)
                }
            }

            Section("Safe mailbox") {
                Text("The safe mailbox lives on this Mac. MailSentry stores sanitized copies of new inbox mail in it and serves them to agents over a local-only connection; agents never get credentials to your real mailbox, and the copies never leave your Mac. No extra account to create.")
                    .font(.caption).foregroundStyle(.secondary)

                if model.enabled, let credentials = model.localCredentials {
                    connectionRow("Server", "127.0.0.1")
                    connectionRow("Port", String(model.localPort))
                    connectionRow("Username", credentials.username)
                    HStack {
                        LabeledContent("Password") {
                            Text(passwordRevealed ? credentials.password : String(repeating: "•", count: 12))
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                        }
                        .accessibilityLabel("Safe mailbox password")
                        .accessibilityValue(passwordRevealed ? credentials.password : "hidden")
                        Button {
                            passwordRevealed.toggle()
                        } label: {
                            Image(systemName: passwordRevealed ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(passwordRevealed ? "Hide password" : "Show password")
                        copyButton(credentials.password, label: "Copy password")
                    }
                    Text("Point any IMAP-speaking agent at these. The connection works only from this Mac, and only while it's on and awake.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button(model.checking ? "Checking…" : "Check Safe Mailbox") { model.testLocal() }
                            .disabled(model.checking)
                        Button("Regenerate Password") { model.regenerateLocalPassword() }
                            .accessibilityHint("The old password stops working at the next login")
                    }
                    if let error = model.serverState?.lastError {
                        Label {
                            Text("Safe mailbox server: \(error)").foregroundStyle(.red)
                        } icon: {
                            Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
                        }
                        .font(.callout)
                        .accessibilityLabel("Safe mailbox server error: \(error)")
                    }
                    if model.serverDead {
                        Label {
                            Text("Safe mailbox server is not running. Check Login Items, or turn mirroring off and on.")
                                .foregroundStyle(.red)
                        } icon: {
                            Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
                        }
                        .font(.callout)
                        .accessibilityLabel("Safe mailbox server is not running")
                    }
                }
                if let status = model.statusMessage {
                    Text(status).font(.caption).textSelection(.enabled)
                }
            }

            Section("Mirroring") {
                Toggle("Mirror new mail into the safe mailbox", isOn: Binding(
                    get: { model.enabled },
                    set: { model.setEnabled($0) }))
                    .disabled(!model.canEnable && !model.enabled)
                if let error = model.toggleError {
                    Label {
                        Text(error).foregroundStyle(.red)
                    } icon: {
                        Image(systemName: "exclamationmark.octagon.fill")
                            .foregroundStyle(.red)
                    }
                    .font(.caption)
                    .accessibilityLabel(error)
                }
                if !model.canEnable && !model.enabled {
                    Text("Set up the gateway mail account first. The mirror copies new mail from it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if model.requiresApproval {
                    HStack {
                        Text("Waiting for your approval in System Settings.")
                            .font(.caption).foregroundStyle(.orange)
                        Button("Open Login Items") { model.openLoginItems() }
                            .font(.caption)
                    }
                }
                Text("The mirror runs only while this Mac is on, logged in, and awake. New mail appears in the safe mailbox with up to a minute's delay. Only new INBOX mail is mirrored: not existing mail, other folders, or read/delete status, in either direction. Attachments, HTML formatting, and link destinations are removed. Mail without positive attribution to your main address (BCC'd mail, some mailing lists) stays private; agents may see less than your inbox, never more.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("What agents can see") {
                LabeledFormField(
                    label: "Main address (defaults to your account address)",
                    placeholder: model.sourceAddress ?? "you@example.com",
                    text: $model.mainAddress)
                    .onChange(of: model.mainAddress) { _, _ in model.saveMainAddress() }
                Text("Only mail addressed to your main address is visible to agents. Mail to any other address, listed here or not, stays private. Listing aliases just labels the private counts below.")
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

            Section("Status") {
                if model.cycleStale {
                    Label {
                        Text("No recent mirror cycle. The mirror runs every minute while this Mac is awake. Check Login Items.")
                            .foregroundStyle(.orange)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    .font(.callout)
                    .accessibilityLabel("No recent mirror cycle")
                }
                if let error = model.displayedMirrorError {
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
        .task {
            // The liveness probes only matter while someone is looking.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                model.refresh()
            }
        }
    }

    private func connectionRow(_ label: String, _ value: String) -> some View {
        HStack {
            LabeledContent(label) {
                Text(value).font(.body.monospaced()).textSelection(.enabled)
            }
            copyButton(value, label: "Copy \(label.lowercased())")
        }
    }

    private func copyButton(_ value: String, label: String) -> some View {
        Button {
            model.copyToPasteboard(value)
        } label: {
            Image(systemName: "doc.on.doc")
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
