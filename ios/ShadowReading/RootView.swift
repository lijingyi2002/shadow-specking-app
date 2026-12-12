import SwiftUI

struct RootView: View {
    @StateObject private var settings = SettingsStore()

    var body: some View {
        NavigationStack {
            if settings.hasSavedConfiguration {
                BrowserView(settings: settings)
            } else {
                SettingsView(settings: settings)
            }
        }
    }
}
