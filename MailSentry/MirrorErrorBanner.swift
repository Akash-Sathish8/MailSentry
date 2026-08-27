import SwiftUI
import ServiceManagement
import GatewayCore

/// The mirror's halt ladder ends in `MirrorState.lastError`; the spec says a
/// halt "surfaces an app-visible error rather than advancing past an
/// unmirrored message." This banner is what makes that true for users who
/// never open Settings — shown in the main window whenever mirroring is
/// enabled but stopped.
@Observable
final class MirrorErrorModel {
    private(set) var haltError: String?

    func refresh() {
        let status = SMAppService.agent(plistName: MirrorModel.agentPlistName).status
        guard status == .enabled else {
            haltError = nil
            return
        }
        let error = MirrorStateStore.appGroup()?.load()?.lastError
        // The helper flags credentials it cannot read; when the app cannot
        // read them either this is plain not-set-up, not a fault.
        if let error, error.contains("credentials unreadable"),
           CredentialStore.load() == nil {
            haltError = nil
            return
        }
        haltError = error
    }
}

struct MirrorErrorBanner: View {
    @Bindable var model: MirrorErrorModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if let error = model.haltError {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Mirroring is stopped").font(.callout.weight(.semibold))
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open Settings") { openSettings() }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.red.opacity(0.1))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Mirroring is stopped: \(error)")
        }
    }
}
