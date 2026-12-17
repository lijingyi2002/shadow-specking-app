import Combine
import Foundation
import Network

/// 监听设备网络状态：无 WLAN 时首页应立即降级，而不是一直等 SMB 连接超时。
@MainActor
final class NetworkMonitor: ObservableObject {
    /// 对 NAS 而言“可用网络”必须是有线/无线局域网；仅有蜂窝时也算离线。
    @Published private(set) var isConnected = false
    @Published private(set) var hasPath = false
    @Published private(set) var isWiFi = false
    @Published private(set) var isWired = false

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.lizhenbang.shadowreading.network")

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let wifi = path.usesInterfaceType(.wifi)
            let wired = path.usesInterfaceType(.wiredEthernet)
            let lanAvailable = satisfied && (wifi || wired)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isConnected = lanAvailable
                self.isWiFi = wifi
                self.isWired = wired
                self.hasPath = true
                Diagnostics.log("network satisfied=\(satisfied) lan=\(lanAvailable) wifi=\(wifi) wired=\(wired)")
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}
