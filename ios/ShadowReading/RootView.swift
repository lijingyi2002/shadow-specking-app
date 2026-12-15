import SwiftUI

struct RootView: View {
    @StateObject private var settings = SettingsStore()

    var body: some View {
        Group {
            if ProcessInfo.processInfo.environment["SMR_DEBUG_SETTINGS"] == "1" {
                NavigationStack {
                    SettingsView(settings: settings)
                }
            } else if settings.hasSavedConfiguration {
                HomeView(settings: settings)
            } else {
                NavigationStack {
                    SettingsView(settings: settings)
                }
            }
        }
        .preferredColorScheme(.light)
    }
}
