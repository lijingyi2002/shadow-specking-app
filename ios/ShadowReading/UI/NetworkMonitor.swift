import Combine
import Foundation
import Network

/// 监听设备网络状态：无 WLAN 时首页应立即降级，而不是一直等 SMB 连接超时。
@MainActor
final class NetworkMonitor: ObservableObject {
    @Published private(set) var isConnected = false
    @Published private(set) var hasPath = false
    @Published private(set) var isWiFi = false

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.lizhenbang.shadowreading.network")

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let connected = path.status == .satisfied
            let wifi = path.usesInterfaceType(.wifi)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isConnected = connected
                self.isWiFi = wifi
                self.hasPath = true
                Diagnostics.log("network status=\(path.status == .satisfied ? "connected" : "offline") wifi=\(wifi)")
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}
