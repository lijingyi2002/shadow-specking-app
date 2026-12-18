import Combine
import Foundation
import Network

/// 监听设备网络状态：无 WLAN 时首页应立即降级，而不是一直等 SMB 连接超时。
@MainActor
final class NetworkMonitor: ObservableObject {
    /// 对 NAS 而言“可用网络”：WiFi、有线，或 VPN/虚拟局域网（Tailscale/WireGuard 等）。
    /// 纯蜂窝、无 VPN 时仍判离线，避免无 WLAN 时白等 SMB 超时。
    @Published private(set) var isConnected = false
    @Published private(set) var hasPath = false
    @Published private(set) var isWiFi = false
    @Published private(set) var isWired = false
    @Published private(set) var isVirtualLAN = false

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.lizhenbang.shadowreading.network")

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let wifi = path.usesInterfaceType(.wifi)
            let wired = path.usesInterfaceType(.wiredEthernet)
            let other = path.usesInterfaceType(.other)
            let interfaceNames = path.availableInterfaces.map { "\($0.name):\($0.type)" }.joined(separator: ",")
            let hasTunnelInterface = path.availableInterfaces.contains { iface in
                let name = iface.name.lowercased()
                return iface.type == .other
                    || name.hasPrefix("utun")
                    || name.hasPrefix("ipsec")
                    || name.hasPrefix("ppp")
                    || name.hasPrefix("tun")
                    || name.hasPrefix("tap")
            }
            // VPN/虚拟局域网：Tailscale/WireGuard/ZeroTier 等在 iOS 上以 other/utun 形态出现；
            // 纯蜂窝没有隧道时不算可用（避免无 WLAN 时白等 12s SMB 超时）。
            let virtualLAN = other || hasTunnelInterface
            let allowSatisfiedDebug = ProcessInfo.processInfo.environment["SMR_NETWORK_ALLOW_SATISFIED"] == "1"
            let lanAvailable = satisfied && (wifi || wired || virtualLAN || allowSatisfiedDebug)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isConnected = lanAvailable
                self.isWiFi = wifi
                self.isWired = wired
                self.isVirtualLAN = virtualLAN
                self.hasPath = true
                Diagnostics.log("network satisfied=\(satisfied) lan=\(lanAvailable) wifi=\(wifi) wired=\(wired) other=\(other) vlan=\(virtualLAN) ifaces=[\(interfaceNames)]")
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}
