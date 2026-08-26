import SwiftUI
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

    var body: some View {
        Form {
            Section("Mail account") {
                Text("Enter the account AI agents will reach through the gateway. Use an app-specific password from your provider, never your main password.")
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
                GroupBox {
                    Text(configSnippet)
                        .font(.caption.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .accessibilityLabel(
                            "MCP configuration snippet pointing your client at the bundled helper. Use the copy buttons below instead of reading it out.")
                }
                HStack {
                    Button("Copy for Claude Desktop") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(configSnippet, forType: .string)
                    }
                    Button("Copy for Claude Code") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(
                            "claude mcp add mailsentry -- \(helperPath)", forType: .string)
                    }
                }
                Text("Add the snippet to claude_desktop_config.json (Claude Desktop → Settings → Developer), then restart the client. Agents connected this way read mail through MailSentry's scanner and need your approval to act.")
                    .font(.caption).foregroundStyle(.secondary)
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

    private var configSnippet: String {
        """
        {
          "mcpServers": {
            "mailsentry": {
              "command": "\(helperPath)"
            }
          }
        }
        """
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
            guard let json = await HelperProcess.check(arguments: ["--check"]) else {
                statusMessage = "The helper did not respond within 30 seconds."
                checking = false
                return
            }
            if let launchError = json["launch-error"] {
                statusMessage = "Could not run the check: \(launchError)"
            } else if json["configured"] == "false" {
                statusMessage = "No saved account found by the helper."
            } else if json["imap"] == "ok", json["smtp"] == "ok" {
                statusMessage = "Connected. You're ready: hook up an AI client below."
            } else {
                statusMessage = "IMAP: \(json["imap"] ?? "unknown")   SMTP: \(json["smtp"] ?? "unknown")"
            }
            checking = false
        }
    }
}
