import SwiftUI

@main
struct MailSentryApp: App {
    @State private var model = FindingsModel()

    var body: some Scene {
        WindowGroup {
            FindingsListView(model: model)
        }
    }
}
