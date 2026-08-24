import GatepostCore
import SwiftUI

struct FindingsListView: View {
    @Bindable var model: FindingsModel
    @State private var statusModel = StatusModel()
    @State private var selection: FindingRecord.ID?
    @State private var showEnableSteps = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                if model.storeAvailable {
                    StatusView(state: statusModel.state) { showEnableSteps = true }
                }
                Group {
                    if !model.storeAvailable {
                        ContentUnavailableView(
                            "Shared Storage Unavailable",
                            systemImage: "externaldrive.badge.exclamationmark",
                            description: Text("MailSentry could not open its app-group container. Run the app from a signed build.")
                        )
                    } else if model.records.isEmpty {
                        ContentUnavailableView(
                            "No Findings",
                            systemImage: "checkmark.shield",
                            description: Text("Messages flagged by the Mail extension will appear here.")
                        )
                    } else {
                        List(model.records, selection: $selection) { record in
                            FindingRow(record: record)
                                .tag(record.id)
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 260, ideal: 320)
            .navigationTitle("Findings")
            .toolbar {
                ToolbarItem {
                    Button(action: reloadAll) {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .keyboardShortcut("r", modifiers: .command)
                }
                ToolbarItem {
                    SettingsLink {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
            }
        } detail: {
            if let record = model.records.first(where: { $0.id == selection }) {
                EvidenceView(record: record)
            } else {
                Text("Select a finding")
                    .foregroundStyle(.secondary)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { reloadAll() }
        }
        .sheet(isPresented: $showEnableSteps) {
            enableStepsSheet
        }
    }

    private func reloadAll() {
        model.reload()
        statusModel.reload()
    }

    private var enableStepsSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Enable MailSentry in Mail")
                .font(.title2.bold())
            EnableStepsView()
            HStack {
                Spacer()
                Button("Done") { showEnableSteps = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}

struct FindingRow: View {
    let record: FindingRecord

    private var detectorNames: String {
        Set(record.findings.map { DetectorDisplay.name(for: $0.detectorID) })
            .sorted().joined(separator: ", ")
    }

    private var tierColor: Color {
        switch record.recommendedAction {
        case .markDangerous: return .red
        case .markSuspicious: return .orange
        case .none: return .gray
        }
    }

    private var tierWord: String {
        switch record.recommendedAction {
        case .markDangerous: return "High confidence"
        case .markSuspicious: return "Possible"
        case .none: return "Informational"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(tierColor)
                .frame(width: 10, height: 10)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.subject ?? "(no subject)")
                    .font(.headline)
                    .lineLimit(1)
                Text(record.sender ?? "(unknown sender)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack {
                    Text(detectorNames)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if record.source == .gateway {
                        Text("Gateway")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                            .accessibilityLabel("Found by the agent gateway")
                    }
                    Spacer()
                    Text(
                        (record.receivedAt ?? record.scannedAt),
                        format: .relative(presentation: .named)
                    )
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(tierWord). \(detectorNames). Subject: \(record.subject ?? "no subject"). From \(record.sender ?? "unknown sender")."
        )
    }
}

extension FindingRecord: @retroactive Identifiable {}
