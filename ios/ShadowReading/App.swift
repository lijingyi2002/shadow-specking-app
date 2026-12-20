import AMSMB2
import SwiftUI

@main
struct ShadowReadingApp: App {
    init() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        Diagnostics.log("app launch \(version) (\(build))")
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
