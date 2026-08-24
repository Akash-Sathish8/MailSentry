import SwiftUI

@main
struct MailSentryApp: App {
    @State private var model = FindingsModel()
    @State private var approvals = ApprovalsModel()
    @State private var activity = ActivityModel()
    @State private var showOnboarding = !UserDefaults.standard.bool(forKey: OnboardingView.completedKey)

    init() {
        #if DEBUG
        GatewayProbeSeed.seedIfNeeded()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            TabView {
                FindingsListView(model: model)
                    .tabItem { Label("Findings", systemImage: "shield.lefthalf.filled") }
                NavigationStack { ApprovalsView(model: approvals) }
                    .tabItem { Label("Approvals", systemImage: "checkmark.circle") }
                    .badge(approvals.pending.count)
                NavigationStack { ActivityView(model: activity) }
                    .tabItem { Label("Activity", systemImage: "list.bullet.rectangle") }
            }
            .sheet(isPresented: $showOnboarding) {
                OnboardingView(isPresented: $showOnboarding)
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
