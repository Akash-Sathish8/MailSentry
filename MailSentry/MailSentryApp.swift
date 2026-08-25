import SwiftUI

@main
struct MailSentryApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = FindingsModel()
    @State private var approvals = ApprovalsModel()
    @State private var activity = ActivityModel()
    @State private var mirrorError = MirrorErrorModel()
    @State private var showOnboarding = !UserDefaults.standard.bool(forKey: OnboardingView.completedKey)

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 0) {
                MirrorErrorBanner(model: mirrorError)
                TabView {
                    FindingsListView(model: model)
                        .tabItem { Label("Findings", systemImage: "shield.lefthalf.filled") }
                    NavigationStack { ApprovalsView(model: approvals) }
                        .tabItem { Label("Approvals", systemImage: "checkmark.circle") }
                        .badge(approvals.pending.count)
                    NavigationStack { ActivityView(model: activity) }
                        .tabItem { Label("Activity", systemImage: "list.bullet.rectangle") }
                }
            }
            .sheet(isPresented: $showOnboarding) {
                OnboardingView(isPresented: $showOnboarding)
            }
            .onAppear { mirrorError.refresh() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { mirrorError.refresh() }
            }
            .task {
                // The helper writes MirrorState from its own process; a halt
                // must surface within a cycle's length without user action.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    mirrorError.refresh()
                }
            }
        }
        .commands {
            CommandGroup(replacing: .help) {
                Button("Welcome to MailSentry") { showOnboarding = true }
            }
        }

        Settings {
            SettingsView()
        }
    }
}
