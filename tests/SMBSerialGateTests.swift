import Foundation

// SMBSerialGate 纯逻辑测试：互斥、抛错释放、等待者唤醒。
// 运行 ./scripts/test-smb-gate.sh

/// 记录临界区内外的并发度，用于验证互斥。
final class ConcurrencyProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private var peak = 0
    private var completed = 0

    func enter() {
        lock.lock()
        current += 1
        peak = max(peak, current)
        lock.unlock()
    }

    func leave() {
        lock.lock()
        current -= 1
        completed += 1
        lock.unlock()
    }

    var peakConcurrency: Int {
        lock.lock()
        defer { lock.unlock() }
        return peak
    }

    var completedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return completed
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = false

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func set() {
        lock.lock()
        storage = true
        lock.unlock()
    }
}

struct GateTestError: Error {}

/// 轮询等待条件成立，避免依赖固定 sleep 时长。
func waitUntil(timeout: Double = 2.0, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return condition()
}

@main
struct SMBSerialGateTests {
    static func main() async {
        startWatchdog()

        await testMutualExclusionUnderConcurrency()
        await testSecondCallerWaitsWhileHeld()
        await testUnlockOnThrow()
        await testAllWaitersDrained()

        finish("SMBSerialGate")
    }

    /// 64 个并发调用同时进入临界区，任何时刻只允许一个在飞。
    static func testMutualExclusionUnderConcurrency() async {
        let gate = SMBSerialGate()
        let probe = ConcurrencyProbe()
        let callers = 64

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<callers {
                group.addTask {
                    _ = try? await gate.withLock {
                        probe.enter()
                        // 故意让出线程，制造真实的重叠窗口。
                        try? await Task.sleep(nanoseconds: 1_000_000)
                        probe.leave()
                    }
                }
            }
        }

        check(probe.peakConcurrency == 1, "临界区内并发度应恒为 1，实际 \(probe.peakConcurrency)")
        check(probe.completedCount == callers, "所有调用都应完成，实际 \(probe.completedCount)/\(callers)")
        check(gate.waitingCount == 0, "结束后不应残留等待者，实际 \(gate.waitingCount)")
    }

    /// 闸门被占用时，后来者必须等待，直到 leave()。
    static func testSecondCallerWaitsWhileHeld() async {
        let gate = SMBSerialGate()
        await gate.enter()

        let flag = Flag()
        let waiter = Task {
            await gate.enter()
            flag.set()
            gate.leave()
        }

        let queued = await waitUntil { gate.waitingCount == 1 }
        check(queued, "后来者应进入等待队列")
        check(!flag.value, "闸门被占用时，后来者不应提前进入临界区")

        gate.leave()
        await waiter.value
        check(flag.value, "leave() 后等待者应被唤醒")
        check(gate.waitingCount == 0, "唤醒后等待队列应清空")
    }

    /// 临界区抛错时也必须释放闸门，否则后续调用永久挂起。
    static func testUnlockOnThrow() async {
        let gate = SMBSerialGate()

        do {
            _ = try await gate.withLock { () -> Int in throw GateTestError() }
            check(false, "抛错的临界区应把错误抛给调用方")
        } catch {
            check(error is GateTestError, "应抛出原始错误")
        }

        let flag = Flag()
        _ = try? await gate.withLock { flag.set() }
        check(flag.value, "抛错后闸门应已释放，后续调用可以进入")
        check(gate.waitingCount == 0, "抛错后不应残留等待者")
    }

    /// 大量排队者全部完成后，等待队列必须清空（无丢失唤醒）。
    static func testAllWaitersDrained() async {
        let gate = SMBSerialGate()
        let probe = ConcurrencyProbe()
        let callers = 200

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<callers {
                group.addTask {
                    _ = try? await gate.withLock {
                        probe.enter()
                        probe.leave()
                    }
                }
            }
        }

        check(probe.completedCount == callers, "200 个调用都应完成，实际 \(probe.completedCount)")
        check(probe.peakConcurrency == 1, "并发度应恒为 1，实际 \(probe.peakConcurrency)")
        check(gate.waitingCount == 0, "等待队列应清空，实际 \(gate.waitingCount)")

        let flag = Flag()
        _ = try? await gate.withLock { flag.set() }
        check(flag.value, "闸门在大量排队后仍应可用")
    }
}
