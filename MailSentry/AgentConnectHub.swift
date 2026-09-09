import AppKit
import SwiftUI

/// One action a client card offers: copy a snippet, open an install link, or
/// export the Claude Desktop extension bundle.
struct ClientAction: Identifiable {
    enum Kind {
        case copy(String)
        case open(URL)
        case exportBundle
    }

    var id: String { label }
    var label: String
    var kind: Kind
}

/// One connectable client, in the KnownProviders preset-table spirit: the
/// gateway itself is client-agnostic (any MCP client that speaks stdio), so
/// everything here is setup UX, not capability.
struct AgentClient: Identifiable {
    var id: String
    var name: String
    var symbol: String
    var actions: [ClientAction]
    var steps: String
    var preview: String?
}

enum KnownAgentClients {
    static func all(helperPath: String) -> [AgentClient] {
        let mcpServersJSON = """
        {
          "mcpServers": {
            "mailsentry": {
              "command": "\(helperPath)"
            }
          }
        }
        """
        let vscodeJSON = """
        {
          "servers": {
            "mailsentry": {
              "type": "stdio",
              "command": "\(helperPath)"
            }
          }
        }
        """
        let zedJSON = """
        {
          "context_servers": {
            "mailsentry": {
              "command": "\(helperPath)"
            }
          }
        }
        """
        let lmStudioJSON = """
        {
          "mcpServers": {
            "mailsentry": {
              "type": "stdio",
              "command": "\(helperPath)"
            }
          }
        }
        """
        let pythonStarter = """
        import json, subprocess

        CMD = "\(helperPath)"
        proc = subprocess.Popen([CMD], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                text=True, bufsize=1)

        def rpc(rid, method, params=None):
            proc.stdin.write(json.dumps({"jsonrpc": "2.0", "id": rid,
                                         "method": method, "params": params or {}}) + "\\n")
            proc.stdin.flush()
            while True:
                reply = json.loads(proc.stdout.readline())
                if reply.get("id") == rid:
                    return reply

        print(rpc(1, "initialize", {"protocolVersion": "2024-11-05", "capabilities": {},
                                    "clientInfo": {"name": "my-agent", "version": "1.0"}}))
        proc.stdin.write(json.dumps({"jsonrpc": "2.0",
                                     "method": "notifications/initialized"}) + "\\n")
        proc.stdin.flush()
        print(rpc(2, "tools/list"))
        """
        let cursorConfig = Data("{\"command\": \"\(helperPath)\"}".utf8)
            .base64EncodedString()
        let cursorLink = URL(
            string: "cursor://anysphere.cursor-deeplink/mcp/install?name=mailsentry&config=\(cursorConfig)")

        return [
            AgentClient(
                id: "claude-desktop", name: "Claude Desktop", symbol: "sparkles",
                actions: [
                    ClientAction(label: "Export Extension…", kind: .exportBundle),
                    ClientAction(label: "Copy JSON Instead", kind: .copy(mcpServersJSON)),
                ],
                steps: "Export MailSentry.mcpb, then drag it into Claude Desktop → Settings → Extensions and click Install. The JSON fallback goes in claude_desktop_config.json (Settings → Developer), then restart Claude Desktop.",
                preview: mcpServersJSON),
            AgentClient(
                id: "claude-code", name: "Claude Code", symbol: "terminal",
                actions: [
                    ClientAction(
                        label: "Copy Terminal Command",
                        kind: .copy("claude mcp add --transport stdio mailsentry -- \(helperPath)")),
                ],
                steps: "Paste into any terminal. Run it inside a project directory to register MailSentry for that project.",
                preview: "claude mcp add --transport stdio mailsentry -- \(helperPath)"),
            AgentClient(
                id: "cursor", name: "Cursor", symbol: "cursorarrow.click.2",
                actions: [
                    cursorLink.map { ClientAction(label: "Add to Cursor", kind: .open($0)) },
                    ClientAction(label: "Copy JSON Instead", kind: .copy(mcpServersJSON)),
                ].compactMap { $0 },
                steps: "The button opens Cursor and registers MailSentry. If nothing happens (some Cursor versions ship the install link broken), paste the JSON into ~/.cursor/mcp.json.",
                preview: mcpServersJSON),
            AgentClient(
                id: "vscode", name: "VS Code", symbol: "chevron.left.forwardslash.chevron.right",
                actions: [
                    ClientAction(
                        label: "Copy Terminal Command",
                        kind: .copy("code --add-mcp '{\"name\":\"mailsentry\",\"command\":\"\(helperPath)\"}'")),
                    ClientAction(label: "Copy mcp.json", kind: .copy(vscodeJSON)),
                ],
                steps: "The command registers MailSentry globally; the JSON goes in .vscode/mcp.json per project. Copilot Chat must be in Agent mode for tools to appear.",
                preview: vscodeJSON),
            AgentClient(
                id: "windsurf", name: "Windsurf", symbol: "wind",
                actions: [ClientAction(label: "Copy JSON", kind: .copy(mcpServersJSON))],
                steps: "Windsurf → Settings → Cascade → MCP Servers → Add Server, then paste.",
                preview: mcpServersJSON),
            AgentClient(
                id: "zed", name: "Zed", symbol: "bolt",
                actions: [ClientAction(label: "Copy JSON", kind: .copy(zedJSON))],
                steps: "Paste into ~/.config/zed/settings.json. Zed reloads servers on save.",
                preview: zedJSON),
            AgentClient(
                id: "lmstudio", name: "LM Studio", symbol: "desktopcomputer",
                actions: [ClientAction(label: "Copy JSON", kind: .copy(lmStudioJSON))],
                steps: "Paste into ~/.lmstudio/mcp.json. LM Studio loads it on save.",
                preview: lmStudioJSON),
            AgentClient(
                id: "gemini", name: "Gemini CLI", symbol: "diamond",
                actions: [ClientAction(label: "Copy JSON", kind: .copy(mcpServersJSON))],
                steps: "Paste into ~/.gemini/settings.json (or .gemini/settings.json in a project).",
                preview: mcpServersJSON),
            AgentClient(
                id: "custom", name: "Your own agent", symbol: "wrench.and.screwdriver",
                actions: [
                    ClientAction(label: "Copy Command Path", kind: .copy(helperPath)),
                    ClientAction(label: "Copy Python Starter", kind: .copy(pythonStarter)),
                ],
                steps: "Launch the command and speak MCP JSON-RPC over stdin and stdout, one message per line; the starter shows the handshake. Read-only agents can skip MCP entirely and read the Safe Mailbox over IMAP with the credentials in the Safe Mailbox tab.",
                preview: pythonStarter),
        ]
    }
}

/// The client picker: a grid of cards, a detail pane with the per-client
/// actions, and honest footnotes. Native controls only, per the design rules.
struct AgentConnectHub: View {
    let helperPath: String

    @State private var selectedID = "claude-desktop"
    @State private var note: String?

    private var clients: [AgentClient] { KnownAgentClients.all(helperPath: helperPath) }
    private var selected: AgentClient? { clients.first { $0.id == selectedID } }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 140), spacing: 8)], spacing: 8) {
            ForEach(clients) { client in
                Button {
                    selectedID = client.id
                    note = nil
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: client.symbol)
                            .font(.title3)
                            .foregroundStyle(selectedID == client.id ? Color.accentColor : .secondary)
                        Text(client.name)
                            .font(.caption)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(selectedID == client.id
                                ? Color.accentColor.opacity(0.12)
                                : Color(nsColor: .quaternarySystemFill)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(selectedID == client.id ? Color.accentColor : .clear, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(client.name)
                .accessibilityAddTraits(selectedID == client.id ? [.isSelected] : [])
            }
        }

        if let client = selected {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    ForEach(Array(client.actions.enumerated()), id: \.element.id) { index, action in
                        if index == 0 {
                            Button(action.label) { perform(action) }
                                .buttonStyle(.borderedProminent)
                        } else {
                            Button(action.label) { perform(action) }
                        }
                    }
                    if let note {
                        Text(note).font(.caption).foregroundStyle(.green)
                    }
                }
                Text(client.steps)
                    .font(.caption).foregroundStyle(.secondary)
                if let preview = client.preview {
                    GroupBox {
                        Text(preview)
                            .font(.caption.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .accessibilityLabel("Setup snippet for \(client.name). Use the copy buttons above instead of reading it out.")
                    }
                }
            }
        }

        Text("Any MCP client that speaks stdio works, and every one of them gets the same protections: sanitized reads and per-action approval. ChatGPT Desktop does not support local MCP servers.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func perform(_ action: ClientAction) {
        switch action.kind {
        case .copy(let text):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            note = "Copied."
        case .open(let url):
            // open returns false with no OS dialog when nothing handles the
            // scheme (e.g., a cursor:// link with Cursor not installed).
            if NSWorkspace.shared.open(url) {
                note = "Opening…"
            } else {
                note = "That app isn't installed — use Copy JSON Instead."
            }
        case .exportBundle:
            exportBundle()
        }
    }

    /// Claude Desktop one-click path: a `.mcpb` extension bundle whose
    /// manifest points at the bundled helper binary.
    private func exportBundle() {
        let manifest: [String: Any] = [
            "mcpb_version": "0.1",
            "name": "mailsentry",
            "display_name": "MailSentry",
            "version": "1.0.0",
            "description": "Sanitized mail reading and approval-gated sending through MailSentry.",
            "author": ["name": "Akash Sathish"],
            "server": [
                "type": "binary",
                "entry_point": helperPath,
                "mcp_config": ["command": helperPath, "args": []],
            ],
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MailSentry.mcpb"
        panel.allowsOtherFileTypes = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let bundle = ZipWriter.archive(entries: [("manifest.json", data)])
            do {
                try bundle.write(to: url)
                note = "Exported. Drag it into Claude Desktop."
            } catch {
                note = "Export failed: \(error.localizedDescription)"
            }
        }
    }
}
