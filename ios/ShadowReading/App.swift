import AMSMB2
import SwiftUI
import VLCKit

@main
struct ShadowReadingApp: App {
    init() {
        VLCLibrary.shared().loggers = [VLCFailureLogger.shared]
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
