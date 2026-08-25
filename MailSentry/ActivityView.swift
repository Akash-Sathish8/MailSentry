import SwiftUI
import GatewayCore
import Observation

/// Tail of the gateway or mirror activity log: every tool call an agent made
/// (or mirror cycle event), envelope detail only. Polled on appear/refresh —
/// the logs are append-only JSONL and cheap to re-read.
@Observable
final class ActivityModel {
    enum Source: String, CaseIterable, Identifiable {
        case gateway = "Gateway"
        case mirror = "Mirror"
        var id: String { rawValue }
    }

    private(set) var entries: [ActivityEntry] = []
    var source: Source = .gateway {
        didSet { reload() }
    }
    private let gatewayLog: ActivityLog?
    private let mirrorLog: ActivityLog?

    init(
        log: ActivityLog? = ActivityLog.appGroup(),
        mirrorLog: ActivityLog? = ActivityLog.mirrorAppGroup()
    ) {
        self.gatewayLog = log
        self.mirrorLog = mirrorLog
    }

    func reload() {
        guard let log = source == .gateway ? gatewayLog : mirrorLog else {
            entries = []
            return
        }
        Task { @MainActor in
            entries = await log.tail()
        }
    }
}

struct ActivityView: View {
    @Bindable var model: ActivityModel

    var body: some View {
        Group {
            if model.entries.isEmpty {
                ContentUnavailableView(
                    model.source == .gateway ? "No gateway activity" : "No mirror activity",
                    systemImage: "list.bullet.rectangle",
                    description: Text(
                        model.source == .gateway
                            ? "Tool calls made by AI agents connected through the gateway will appear here."
                            : "Mirror cycles — messages copied, kept private, or stubbed — will appear here once the safe mailbox is enabled."))
            } else {
                Table(model.entries) {
                    TableColumn("Time") { entry in
                        Text(entry.timestamp, format: .dateTime.hour().minute().second())
                    }
                    .width(90)
                    TableColumn("Tool") { entry in
                        Text(entry.tool).font(.body.monospaced())
                    }
                    .width(140)
                    TableColumn("Detail") { entry in
                        Text(entry.argsSummary).lineLimit(1)
                    }
                    TableColumn("Verdict") { entry in
                        Text(entry.verdictTier ?? "-")
                            .accessibilityLabel(entry.verdictTier ?? "No verdict")
                    }
                    .width(70)
                    TableColumn("Outcome") { entry in
                        Text(entry.outcome)
                    }
                    .width(110)
                }
            }
        }
        .navigationTitle("Agent Activity")
        .toolbar {
            Picker("Log", selection: $model.source) {
                ForEach(ActivityModel.Source.allCases) { source in
                    Text(source.rawValue).tag(source)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Activity log source")
            Button {
                model.reload()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
        }
        .onAppear { model.reload() }
    }
}

extension ActivityEntry: @retroactive Identifiable {
    public var id: String { "\(timestamp.timeIntervalSince1970)-\(tool)-\(outcome)" }
}
