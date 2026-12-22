import SwiftUI
import UIKit
import Darwin

struct RootView: View {
    @StateObject private var settings = SettingsStore()
    @Environment(\.scenePhase) private var scenePhase
    @State private var wasBackground = false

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
        .task {
            // 预热系统 TTS：避免第一次点词卡喇叭时等语音引擎加载。
            VocabularySpeaker.shared.prewarm()
        }
        .onChange(of: scenePhase) { _, phase in
            Diagnostics.log("scene phase=\(phase) memoryMB=\(String(format: "%.1f", Self.memoryMB()))")
            if phase == .background {
                wasBackground = true
                SMBClientKeeper.shared.markAllStale()
                Diagnostics.log("smb clients marked stale for background")
                NotificationCenter.default.post(name: .smrDidEnterBackground, object: nil)
            } else if phase == .active, wasBackground {
                wasBackground = false
                NotificationCenter.default.post(name: .smrResumedFromBackground, object: nil)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            Diagnostics.log("memory warning memoryMB=\(String(format: "%.1f", Self.memoryMB()))")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
            Diagnostics.log("app will terminate memoryMB=\(String(format: "%.1f", Self.memoryMB()))")
        }
    }

    private static func memoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Double(info.resident_size) / 1_048_576
    }
}

extension Notification.Name {
    static let smrResumedFromBackground = Notification.Name("smrResumedFromBackground")
    static let smrDidEnterBackground = Notification.Name("smrDidEnterBackground")
}
