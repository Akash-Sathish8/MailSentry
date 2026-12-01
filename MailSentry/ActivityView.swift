import SwiftUI
import GatewayCore
import Observation

/// Tail of the gateway activity log: every tool call an agent made, envelope
/// detail only. Polled on appear/refresh — the log is append-only JSONL and
/// cheap to re-read.
@Observable
final class ActivityModel {
    private(set) var entries: [ActivityEntry] = []
    private let log: ActivityLog?

    init(log: ActivityLog? = ActivityLog.appGroup()) {
        self.log = log
    }

    func reload() {
        guard let log else {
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
                    "No gateway activity",
                    systemImage: "list.bullet.rectangle",
                    description: Text(
                        "Tool calls made by AI agents connected through the gateway will appear here."))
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
