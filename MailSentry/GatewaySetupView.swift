import SwiftUI
import GatewayCore

/// Gateway setup: mail account (stored only in the keychain), connection
/// check (run inside the helper so the app itself never needs a network
/// entitlement), MCP config snippet, and the action policy.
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
    @State private var configured = false
    @State private var statusMessage: String?
    @State private var checking = false

    var body: some View {
        Form {
            Section("Mail account") {
                TextField("Email address", text: $email)
                    .textContentType(.emailAddress)
                    .onChange(of: email) { _, newValue in applyPreset(for: newValue) }
                TextField("Display name (optional)", text: $displayName)
                SecureField("App-specific password", text: $password)
                if let appPasswordHint {
                    Text(appPasswordHint).font(.caption).foregroundStyle(.secondary)
                }
                TextField("IMAP server", text: $imapHost)
                TextField("IMAP port", text: $imapPort)
                TextField("SMTP server", text: $smtpHost)
                TextField("SMTP port", text: $smtpPort)
                if !sendSupported {
                    Text("Sending is not available for this provider yet — its mail server needs a connection type MailSentry adds in a later update. Reading, scanning, and approvals still work.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            Section {
                HStack {
                    Button("Save to Keychain", action: save)
                    Button(checking ? "Testing…" : "Test Connection", action: runCheck)
                        .disabled(!configured || checking)
                }
                if let statusMessage {
                    Text(statusMessage).font(.caption).textSelection(.enabled)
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
                Text("Every action an agent requests — sending, moving, marking, flagging — requires your approval in the Approvals tab. Sending always requires approval; that is not configurable.")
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
        guard let preset = KnownProviders.preset(forEmail: address) else { return }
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
        guard email.contains("@"), !password.isEmpty, !imapHost.isEmpty, !smtpHost.isEmpty,
              let imap = UInt16(imapPort), let smtp = UInt16(smtpPort)
        else {
            statusMessage = "Fill in the address, password, servers, and ports first."
            return
        }
        let account = GatewayAccount(
            emailAddress: email, displayName: displayName.isEmpty ? nil : displayName,
            imapHost: imapHost, imapPort: imap, smtpHost: smtpHost, smtpPort: smtp)
        do {
            try CredentialStore.save(account: account, password: password)
            configured = true
            password = ""
            statusMessage = "Saved to your keychain."
        } catch {
            statusMessage = "Keychain save failed: \(error)"
        }
    }

    private func runCheck() {
        checking = true
        statusMessage = nil
        let url = URL(fileURLWithPath: helperPath)
        Task {
            let outcome = await Self.performCheck(helper: url)
            statusMessage = outcome
            checking = false
        }
    }

    /// Spawns the helper's one-shot check; the helper owns the sockets.
    private static func performCheck(helper: URL) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = helper
                process.arguments = ["--check"]
                let stdout = Pipe()
                process.standardOutput = stdout
                process.standardError = Pipe()
                do {
                    try process.run()
                    process.waitUntilExit()
                    let data = stdout.fileHandleForReading.readDataToEndOfFile()
                    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: String]
                    else {
                        continuation.resume(returning: "Check produced no result — see Console for helper logs.")
                        return
                    }
                    if json["configured"] == "false" {
                        continuation.resume(returning: "No saved account found by the helper.")
                    } else {
                        let imap = json["imap"] ?? "unknown"
                        let smtp = json["smtp"] ?? "unknown"
                        continuation.resume(returning: "IMAP: \(imap)   SMTP: \(smtp)")
                    }
                } catch {
                    continuation.resume(returning: "Could not launch the gateway helper: \(error.localizedDescription)")
                }
            }
        }
    }
}
