import SwiftUI

struct RootView: View {
    @StateObject private var settings = SettingsStore()
    @Environment(\.scenePhase) private var scenePhase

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
        .onChange(of: scenePhase) { _, phase in
            Diagnostics.log("scene phase=\(phase)")
        }
    }
}
