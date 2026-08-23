import SwiftUI

@main
struct MailSentryApp: App {
    @State private var model = FindingsModel()
    @State private var showOnboarding = !UserDefaults.standard.bool(forKey: OnboardingView.completedKey)

    var body: some Scene {
        WindowGroup {
            FindingsListView(model: model)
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
