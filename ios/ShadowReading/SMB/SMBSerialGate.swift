import Foundation

/// 串行闸门：保证同一时刻只有一个 AMSMB2 操作在飞。
///
/// AMSMB2 内部用 concurrent DispatchQueue 派发所有操作（`q.async`），`operationCount` 只计数不串行化，
/// 同一个 `SMB2Client`（libsmb2 context）会被并发调用。libsmb2 的 context 是单连接单命令序列，
/// 不保证线程安全；`disconnectShare()` 默认还不等 in-flight 操作结束就拆连接。
///
/// 不能用 actor 隔离代替：actor 在 `await` 期间可重入，挡不住并发调用。
/// 临界区必须跨 `await` 持有，所以这里用显式闸门 + 等待队列。
final class SMBSerialGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// 进入临界区；有人占用时挂起排队。
    func enter() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if isBusy {
                waiters.append(continuation)
                lock.unlock()
            } else {
                isBusy = true
                lock.unlock()
                continuation.resume()
            }
        }
    }

    /// 离开临界区，唤醒下一个等待者。
    func leave() {
        lock.lock()
        let next = waiters.isEmpty ? nil : waiters.removeFirst()
        if next == nil { isBusy = false }
        lock.unlock()
        next?.resume()
    }

    /// 包住一段跨 `await` 的临界区；抛错时同样释放。
    ///
    /// 调用方不得在 `operation` 内再次进入同一个闸门（不可重入）。
    func withLock<T>(_ operation: () async throws -> T) async throws -> T {
        await enter()
        do {
            let value = try await operation()
            leave()
            return value
        } catch {
            leave()
            throw error
        }
    }

    /// 当前排队等待的调用数（诊断用）。
    var waitingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return waiters.count
    }
}
