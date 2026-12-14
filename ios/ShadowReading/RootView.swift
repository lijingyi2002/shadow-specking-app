import SwiftUI

struct RootView: View {
    @StateObject private var settings = SettingsStore()

    var body: some View {
        if settings.hasSavedConfiguration {
            HomeView(settings: settings)
        } else {
            NavigationStack {
                SettingsView(settings: settings)
            }
        }
    }
}
