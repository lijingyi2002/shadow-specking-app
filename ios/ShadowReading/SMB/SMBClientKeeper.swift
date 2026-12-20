import Foundation

/// 防止 AMSMB2 的 SMB2Client 在主线程 deinit。
///
/// 无网络时 `SMB2Client.deinit` 会同步 `disconnect()` 并等待 NAS 回复（`poll_for_reply`）；
/// 如果此时正好是 App 进入后台、SwiftUI 释放 `ThumbnailStore`/`PlaybackLauncher`，
/// 主线程会被阻塞超过 5 秒，触发 iOS watchdog（0x8BADF00D）直接杀进程。
///
/// 这里把 SMBClient 的释放推迟到后台队列：App 活着时保留最近几个连接；
/// 被淘汰的旧连接只在后台队列释放，主线程不碰 AMSMB2 的同步析构。
final class SMBClientKeeper {
    static let shared = SMBClientKeeper()

    private let lock = NSLock()
    private var clients: [SMBClient] = []
    private let releaseQueue = DispatchQueue(label: "com.lizhenbang.shadowreading.smb.release", qos: .utility)
    private let maxRetained = 8

    private init() {}

    func retain(_ client: SMBClient) {
        lock.lock()
        clients.append(client)
        var evicted: SMBClient?
        if clients.count > maxRetained {
            evicted = clients.removeFirst()
        }
        let count = clients.count
        lock.unlock()
        if let evicted {
            // 旧连接在后台队列释放；即使 disconnect 卡住也不会拖死主线程。
            releaseQueue.async {
                _ = evicted
            }
        }
        Diagnostics.log("smb client retained count=\(count)")
    }

    func invalidateAllForBackground() async {
        lock.lock()
        let snapshot = clients
        lock.unlock()
        for client in snapshot {
            await client.invalidateForBackground()
        }
    }
}
