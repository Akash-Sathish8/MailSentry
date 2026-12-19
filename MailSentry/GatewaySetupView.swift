import SwiftUI
import GatepostCore
import GatewayCore

/// Gateway setup: mail account (stored only in the keychain), connection
/// check (run inside the helper so the app itself never needs a network
/// entitlement), MCP config snippet, and the action policy.
///
/// Fields are deliberately bordered, left-aligned boxes with placeholders —
/// the trailing-aligned System Settings field style read as "not editable"
/// in practice (owner feedback 2026-08-24).
struct GatewaySetupView: View {
    @Bindable var model: SettingsModel

    @State private var email = ""
    @State private var displayName = ""
    @State private var password = ""
    @State private var imapHost = ""
    @State private var imapPort = "993"
    @State private var smtpHost = ""
    @State private var smtpPort = "465"
    @State private var sendSupported = true
    @State private var appPasswordHint: String?
    @State private var serversExpanded = false
    @State private var configured = false
    @State private var statusMessage: String?
    @State private var checking = false
    @State private var mainAddress = ""
    @State private var readsFromServer = false
    private let settings = Settings()

    var body: some View {
        Form {
            Section("What agents can see") {
                LabeledFormField(
                    label: "Your main address",
                    placeholder: email.isEmpty ? "you@example.com" : email,
                    text: $mainAddress)
                    .onChange(of: mainAddress) { _, newValue in
                        settings.setAgentMainAddress(newValue)
                    }
                Text("Agents read cleaned copies of new messages to this address that Apple Mail processes after MailSentry is turned on. Mail to any other address, including aliases like you+banking@example.com, stays private. No password is needed to read.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Read from the mail server instead", isOn: $readsFromServer)
                    .onChange(of: readsFromServer) { _, newValue in
                        settings.setGatewayReadsFromServer(newValue)
                    }
                Text(readsFromServer
                     ? "Agents read your mail server through the account below, including older mail. Hidden content is still removed before agents see it."
                     : "Turn this on only if agents need mail from before MailSentry was set up. It uses the account below.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Changes apply the next time your AI client starts the gateway.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Mail account (for actions)") {
                Text("Needed only if agents may send, move, or flag mail (each action still needs your approval), or to read from the server. Use an app-specific password from your provider, never your main password.")
                    .font(.caption).foregroundStyle(.secondary)

                LabeledFormField(label: "Email address", placeholder: "you@example.com", text: $email)
                    .onChange(of: email) { _, newValue in applyPreset(for: newValue) }
                if let appPasswordHint {
                    Text("Get an app password: \(appPasswordHint)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledFormField(label: "App-specific password", placeholder: "xxxx-xxxx-xxxx-xxxx", text: $password, secure: true)
                LabeledFormField(label: "Display name (optional)", placeholder: "Shown on mail agents send", text: $displayName)

                DisclosureGroup("Server settings", isExpanded: $serversExpanded) {
                    Text("Filled in automatically for common providers.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        LabeledFormField(label: "IMAP server", placeholder: "imap.example.com", text: $imapHost)
                        LabeledFormField(label: "Port", placeholder: "993", text: $imapPort).frame(width: 80)
                            .accessibilityLabel("IMAP port")
                    }
                    HStack(spacing: 12) {
                        LabeledFormField(label: "SMTP server", placeholder: "smtp.example.com", text: $smtpHost)
                        LabeledFormField(label: "Port", placeholder: "465", text: $smtpPort).frame(width: 80)
                            .accessibilityLabel("SMTP port")
                    }
                }
                if !sendSupported {
                    Text("Sending is not available for this provider yet. Its mail server needs a connection type MailSentry adds in a later update. Reading, scanning, and approvals still work.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            Section {
                HStack {
                    Button("Save to Keychain", action: save)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canSave)
                        .accessibilityHint("Stores the account only in your keychain")
                    Button(checking ? "Testing…" : "Test Connection", action: runCheck)
                        .disabled(!configured || checking)
                }
                if !configured {
                    Text("Save the account first. Test Connection lights up once it's in your keychain.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let statusMessage {
                    Text(statusMessage).font(.caption).textSelection(.enabled)
                        .foregroundStyle(
                            statusMessage.localizedCaseInsensitiveContains("error")
                                || statusMessage.localizedCaseInsensitiveContains("failed")
                                ? .red
                                : statusMessage.hasPrefix("Connected") ? .green : .primary)
                        .accessibilityLabel("Connection status: \(statusMessage)")
                }
                Text("The password is stored only in your keychain, shared with the gateway helper. It never touches the app group or leaves this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Connect your AI client") {
                AgentConnectHub(helperPath: helperPath)
            }
            Section("Agent action policy") {
                Text("Every action an agent requests (sending, moving, marking, flagging) requires your approval in the Approvals tab. Sending always requires approval; that is not configurable.")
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
        }
        .formStyle(.grouped)
        .onAppear(perform: loadExisting)
    }

    private var canSave: Bool {
        email.contains("@") && !password.isEmpty && !imapHost.isEmpty && !smtpHost.isEmpty
            && UInt16(imapPort) != nil && UInt16(smtpPort) != nil
    }

    private var helperPath: String {
        Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/MailSentryGateway.app/Contents/MacOS/MailSentryGateway")
            .path
    }

    private func applyPreset(for address: String) {
        guard let preset = KnownProviders.preset(forEmail: address) else {
            if address.contains("@"), address.split(separator: "@").last?.contains(".") == true {
                // Unknown provider: the user has to supply servers themselves.
                serversExpanded = true
                appPasswordHint = nil
            }
            return
        }
        imapHost = preset.imapHost
        imapPort = String(preset.imapPort)
        smtpHost = preset.smtpHost
        smtpPort = String(preset.smtpPort)
        sendSupported = preset.sendSupported
        appPasswordHint = preset.appPasswordHint
    }

    private func loadExisting() {
        mainAddress = settings.agentMainAddress ?? ""
        readsFromServer = settings.gatewayReadsFromServer
        guard let (account, _) = CredentialStore.load() else { return }
        email = account.emailAddress
        displayName = account.displayName ?? ""
        imapHost = account.imapHost
        imapPort = String(account.imapPort)
        smtpHost = account.smtpHost
        smtpPort = String(account.smtpPort)
        configured = true
        statusMessage = "Account configured. The saved password is not displayed."
    }

    private func save() {
        guard canSave, let imap = UInt16(imapPort), let smtp = UInt16(smtpPort) else {
            statusMessage = "Fill in the address, password, servers, and ports first."
            return
        }
        let account = GatewayAccount(
            emailAddress: email, displayName: displayName.isEmpty ? nil : displayName,
            imapHost: imapHost, imapPort: imap, smtpHost: smtpHost, smtpPort: smtp)
        do {
            try CredentialStore.save(account: account, password: password)
            configured = true
            // The extension cannot read the keychain, so the store path needs
            // the main address written down; default it to the account.
            if mainAddress.trimmingCharacters(in: .whitespaces).isEmpty {
                mainAddress = email
                settings.setAgentMainAddress(email)
            }
            statusMessage = "Saved to your keychain. Testing the connection…"
            // Verify immediately: a bad app password should say so here, not
            // wait for the user to discover the Test Connection button.
            runCheck()
        } catch {
            statusMessage = "Keychain save failed: \(error)"
        }
    }

    private func runCheck() {
        checking = true
        statusMessage = nil
        Task {
            guard let json = await HelperProcess.check() else {
                statusMessage = "The helper did not respond within 30 seconds."
                checking = false
                return
            }
            if let launchError = json["launch-error"] {
                statusMessage = "Could not run the check: \(launchError)"
            } else if json["configured"] == "false" {
                statusMessage = "No saved account found by the helper."
            } else if json["imap"] == "ok", json["smtp"] == "ok" {
                statusMessage = "Connected. You're ready: add an AI client below."
            } else {
                statusMessage = "IMAP: \(json["imap"] ?? "unknown")   SMTP: \(json["smtp"] ?? "unknown")"
            }
            checking = false
        }
    }
}
