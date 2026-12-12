import AMSMB2
import SwiftUI

@main
struct ShadowReadingApp: App {
    init() {
        Diagnostics.log("app launch \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")")
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
