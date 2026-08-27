import SwiftUI
import GatewayCore

/// Pending agent actions with full detail — every recipient, the subject, and
/// the complete body — because approving something you can't fully see isn't
/// approval. This is the human side of the outbound policy.
struct ApprovalsView: View {
    @Bindable var model: ApprovalsModel

    var body: some View {
        Group {
            if !model.queueAvailable {
                ContentUnavailableView(
                    "Approvals unavailable",
                    systemImage: "externaldrive.badge.exclamationmark",
                    description: Text("MailSentry could not open its app-group container."))
            } else if model.pending.isEmpty && model.history.isEmpty {
                ContentUnavailableView(
                    "No agent actions",
                    systemImage: "checkmark.shield",
                    description: Text(
                        "When an AI agent connected through the gateway asks to send mail or change your mailbox, the request appears here for your approval."))
            } else {
                List {
                    if let message = model.errorMessage {
                        Label {
                            Text(message).foregroundStyle(.red)
                        } icon: {
                            Image(systemName: "exclamationmark.octagon.fill")
                                .foregroundStyle(.red)
                        }
                        .font(.callout)
                        .accessibilityLabel(message)
                    }
                    if !model.pending.isEmpty {
                        Section("Awaiting your approval") {
                            ForEach(model.pending) { action in
                                PendingActionRow(action: action, model: model)
                            }
                        }
                    }
                    if !model.history.isEmpty {
                        Section("History") {
                            ForEach(model.history) { action in
                                HistoryRow(action: action)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Approvals")
        .toolbar {
            Button {
                model.reload(notify: false)
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
        }
    }
}

private struct PendingActionRow: View {
    let action: PendingAction
    let model: ApprovalsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ActionSummary(action: action)

            if case .send(let payload) = action.kind {
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("To") { Text(payload.to.joined(separator: ", ")) }
                    LabeledContent("Subject") { Text(payload.subject) }
                    if let body = payload.bodyText {
                        GroupBox("Full message body") {
                            ScrollView {
                                Text(body)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(maxHeight: 160)
                        }
                    }
                }
                .font(.callout)
            }

            HStack {
                Text("Expires \(action.expiresAt, format: .relative(presentation: .named))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Deny", role: .destructive) { model.deny(action) }
                    .accessibilityLabel("Deny this \(action.kind.name) action")
                Button("Approve") { model.approve(action) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("Approve this \(action.kind.name) action")
            }
        }
        .padding(.vertical, 6)
    }
}

private struct HistoryRow: View {
    let action: PendingAction

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                ActionSummary(action: action)
                Spacer()
                Text(action.status.rawValue.capitalized)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(statusColor)
            }
            if let reason = action.denialReason {
                Text("Denied automatically: \(reason)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let reason = action.failureReason {
                Text("Failed: \(reason)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(action.createdAt, format: .dateTime)
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    private var accessibilitySummary: String {
        var parts = [
            "\(action.kind.name) action",
            action.status.rawValue,
            action.createdAt.formatted(date: .abbreviated, time: .shortened),
        ]
        if let reason = action.denialReason { parts.append("Denied automatically: \(reason)") }
        if let reason = action.failureReason { parts.append("Failed: \(reason)") }
        return parts.joined(separator: ", ")
    }

    private var statusColor: Color {
        switch action.status {
        case .executed: return .green
        case .denied, .failed: return .red
        case .expired: return .secondary
        case .pending, .approved: return .orange
        }
    }
}

private struct ActionSummary: View {
    let action: PendingAction

    var body: some View {
        switch action.kind {
        case .send(let payload):
            Label("Send email to \(payload.to.joined(separator: ", "))", systemImage: "paperplane")
                .font(.headline)
        case .move(let id, let mailbox):
            Label("Move message to “\(mailbox)”", systemImage: "folder")
                .font(.headline)
                .help(id)
        case .markRead(let id):
            Label("Mark message as read", systemImage: "envelope.open")
                .font(.headline)
                .help(id)
        case .flag(let id):
            Label("Flag message", systemImage: "flag")
                .font(.headline)
                .help(id)
        }
    }
}
