import SwiftUI
import ServiceManagement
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

                field("Email address", placeholder: "you@example.com", text: $email)
                    .onChange(of: email) { _, newValue in applyPreset(for: newValue) }
                if let appPasswordHint {
                    Text("Get an app password: \(appPasswordHint)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                field("App-specific password", placeholder: "xxxx-xxxx-xxxx-xxxx", text: $password, secure: true)
                field("Display name (optional)", placeholder: "Shown on mail agents send", text: $displayName)

                DisclosureGroup("Server settings", isExpanded: $serversExpanded) {
                    Text("Filled in automatically for common providers.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        field("IMAP server", placeholder: "imap.example.com", text: $imapHost)
                        field("Port", placeholder: "993", text: $imapPort).frame(width: 80)
                    }
                    HStack(spacing: 12) {
                        field("SMTP server", placeholder: "smtp.example.com", text: $smtpHost)
                        field("Port", placeholder: "465", text: $smtpPort).frame(width: 80)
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
                    Button(checking ? "Testing…" : "Test Connection", action: runCheck)
                        .disabled(!configured || checking)
                }
                if !configured {
                    Text("Save the account first. Test Connection lights up once it's in your keychain.")
                        .font(.caption).foregroundStyle(.secondary)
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
            #if DEBUG
            // M0 probe support, deleted after the launchd verdict is recorded
            // in docs/phase3-mirror.md.
            Section("Mirror probe (temporary)") {
                HStack {
                    Button("Register") {
                        do {
                            try SMAppService.agent(
                                plistName: "com.akashsathish.mailsentry.mirror.plist").register()
                            probeStatus = describeProbeStatus()
                        } catch {
                            probeStatus = "register failed: \(error)"
                        }
                    }
                    Button("Status") { probeStatus = describeProbeStatus() }
                    Button("Unregister") {
                        try? SMAppService.agent(
                            plistName: "com.akashsathish.mailsentry.mirror.plist").unregister()
                        probeStatus = describeProbeStatus()
                    }
                    Button("Open Login Items") {
                        SMAppService.openSystemSettingsLoginItems()
                    }
                }
                if let probeStatus {
                    Text(probeStatus).font(.caption).textSelection(.enabled)
                }
            }
            #endif
        }
        .formStyle(.grouped)
        .onAppear(perform: loadExisting)
    }

    #if DEBUG
    @State private var probeStatus: String?

    private func describeProbeStatus() -> String {
        switch SMAppService.agent(plistName: "com.akashsathish.mailsentry.mirror.plist").status {
        case .notRegistered: return "status: not registered"
        case .enabled: return "status: enabled (probe ran; check mirror-probe.log)"
        case .requiresApproval: return "status: requires approval in System Settings, Login Items"
        case .notFound: return "status: plist not found in the app bundle"
        @unknown default: return "status: unknown"
        }
    }
    #endif

    /// Label above a bordered, left-aligned field: unmistakably a place to type.
    private func field(
        _ label: String, placeholder: String, text: Binding<String>, secure: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            // Alignment applied directly to each field: the grouped form
            // style pushes text-field content trailing via the environment,
            // and typing must start at the left edge like any normal field.
            if secure {
                SecureField(placeholder, text: text)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .autocorrectionDisabled()
                    .accessibilityLabel(label)
            } else {
                TextField(placeholder, text: text)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .autocorrectionDisabled()
                    .accessibilityLabel(label)
            }
        }
        .padding(.vertical, 2)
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
            password = ""
            statusMessage = "Saved to your keychain. Now hit Test Connection."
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
                // Discard stderr instead of piping it: an unread pipe fills
                // and deadlocks a chatty child. Read stdout to EOF before
                // waiting for exit for the same reason.
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    let data = stdout.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: String]
                    else {
                        continuation.resume(returning: "Check produced no result. See Console for helper logs.")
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
