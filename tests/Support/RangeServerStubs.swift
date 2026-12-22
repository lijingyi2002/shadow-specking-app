import Foundation

// LocalRangeServer 测试用的替身：让 LocalRangeServer.swift 不依赖 AMSMB2 / 诊断日志即可编译。
// 只实现 LocalRangeServer 实际用到的成员；不参与 App 构建。

enum Diagnostics {
    static func log(_ message: String) {}
}

/// 记录每次读取的 Range，并按固定 payload 返回数据。
final class SMBClient: @unchecked Sendable {
    private let lock = NSLock()
    private var ranges: [Range<Int64>] = []

    let payload: Data

    init(payload: Data) {
        self.payload = payload
    }

    var readCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return ranges.count
    }

    var requestedRanges: [Range<Int64>] {
        lock.lock()
        defer { lock.unlock() }
        return ranges
    }

    func resetCounters() {
        lock.lock()
        ranges.removeAll()
        lock.unlock()
    }

    func read(path: String, range: Range<Int64>? = nil) async throws -> Data {
        lock.lock()
        if let range { ranges.append(range) }
        lock.unlock()
        guard let range else { return payload }
        let lower = Int(max(0, range.lowerBound))
        let upper = Int(min(Int64(payload.count), range.upperBound))
        guard lower < upper else { return Data() }
        return payload.subdata(in: lower..<upper)
    }
}
