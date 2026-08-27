import GatepostCore
import SwiftUI

/// Compact status banner shown above the findings list. Active is reassuring
/// (green, last scan time); Waiting is neutral and offers the enable steps —
/// it is not an error, because "no message scanned yet" is a normal state.
struct StatusView: View {
    let state: StatusModel.State
    var onShowEnableSteps: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .font(.title3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if case .waiting = state {
                Button("How to enable", action: onShowEnableSteps)
                    .buttonStyle(.link)
            }
        }
        .padding(10)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title). \(subtitle)")
    }

    private var icon: String {
        switch state {
        case .active: return "checkmark.shield.fill"
        case .mailNotRunning: return "pause.circle"
        case .waiting: return "clock.badge.questionmark"
        }
    }

    private var tint: Color {
        switch state {
        case .active: return .green
        case .mailNotRunning, .waiting: return .secondary
        }
    }

    private var title: String {
        switch state {
        case .active: return "Active"
        case .mailNotRunning: return "Mail is not running"
        case .waiting: return "Waiting for the first message"
        }
    }

    private var subtitle: String {
        switch state {
        case .active(let lastScan):
            return "Last scan \(lastScan.formatted(.relative(presentation: .named)))."
        case .mailNotRunning(let lastScan):
            return "MailSentry scans new messages only while Mail is open. Last scan \(lastScan.formatted(.relative(presentation: .named)))."
        case .waiting:
            return "MailSentry hasn’t scanned a message yet. If you haven’t enabled the extension in Mail, do that first."
        }
    }
}
