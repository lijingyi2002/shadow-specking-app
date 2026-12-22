import AMSMB2
import Foundation

/// 媒体库里的一个条目。
struct SMBItem: Identifiable, Hashable {
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64
    let modified: Date?

    var id: String { path }

    var fileExtension: String {
        (name as NSString).pathExtension.lowercased()
    }

    var isVideo: Bool {
        ["mp4", "m4v", "mov", "mkv", "webm", "avi", "ts", "m2ts", "flv", "wmv"].contains(fileExtension)
    }

    var isSubtitle: Bool {
        fileExtension == "srt"
    }
}

enum SMBClientError: LocalizedError {
    case invalidAddress
    case notConnected

    var errorDescription: String? {
        switch self {
        case .invalidAddress:
            return "NAS 地址不合法"
        case .notConnected:
            return "SMB 尚未连接"
        }
    }
}

/// AMSMB2 的薄封装：连接 share、列目录、按 Range 读取。
///
/// 所有对 `SMB2Manager` 的调用都经过 `SMBSerialGate` 串行化：缩略图、目录浏览和播放器的
/// Range 读取共用同一个 client，AMSMB2 自身不串行化（见 `SMBSerialGate`）。
/// 副作用是这些调用不再并行——SMB 单连接本来也跑不赢并发，串行换的是正确性。
final class SMBClient: @unchecked Sendable {
    private let manager: SMB2Manager
    private let share: String
    private let lock = NSLock()
    private let gate = SMBSerialGate()
    private var connected = false

    var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return connected
    }

    init(host: String, share: String, username: String, password: String, domain: String, port: UInt16 = 445) throws {
        let address = port == 445 ? "smb://\(host)" : "smb://\(host):\(port)"
        guard let url = URL(string: address), url.host != nil else {
            throw SMBClientError.invalidAddress
        }
        let credential = URLCredential(
            user: username,
            password: password,
            persistence: .forSession
        )
        guard let manager = SMB2Manager(url: url, domain: domain, credential: credential) else {
            throw SMBClientError.invalidAddress
        }
        manager.timeout = 20
        self.manager = manager
        self.share = share
        SMBClientKeeper.shared.retain(self)
    }

    func connect() async throws {
        try await gated { try await self.connectIfNeeded() }
    }

    func disconnect() {
        lock.lock()
        connected = false
        lock.unlock()
        Task { [gate, manager] in
            try? await gate.withLock { try await manager.disconnectShare() }
        }
    }

    /// 只标记旧连接失效；不在后台异步断开，避免与前台重连/读取竞争。
    func markStale() {
        lock.lock()
        connected = false
        lock.unlock()
    }

    /// 列举目录；返回目录在前、名称排序的稳定顺序。
    func list(path: String) async throws -> [SMBItem] {
        try await gated {
            try await self.connectIfNeeded()
            return try await self.listItems(path: path)
        }
    }

    func size(path: String) async throws -> Int64 {
        try await gated {
            try await self.connectIfNeeded()
            let attributes = try await self.manager.attributesOfItem(atPath: self.normalized(path))
            return (attributes[.fileSizeKey] as? NSNumber)?.int64Value ?? 0
        }
    }

    func read(path: String, range: Range<Int64>? = nil) async throws -> Data {
        try await gated {
            try await self.connectIfNeeded()
            let target = self.normalized(path)
            if let range {
                let upper = max(range.lowerBound, range.upperBound)
                return try await self.manager.contents(atPath: target, range: range.lowerBound..<upper)
            }
            let attributes = try await self.manager.attributesOfItem(atPath: target)
            let size = (attributes[.fileSizeKey] as? NSNumber)?.int64Value ?? 0
            guard size > 0 else { return Data() }
            return try await self.manager.contents(atPath: target, range: 0..<size)
        }
    }

    /// 找视频同目录下同名的 SRT。优先 demo.srt，其次 demo.en.srt。
    /// 写文件到 SMB 共享；用于把提取出的字幕优先放回源目录。
    func write(path: String, data: Data) async throws {
        try await gated {
            try await self.connectIfNeeded()
            try await self.manager.write(data: data, toPath: self.normalized(path), progress: { _ in true })
        }
    }

    func findSubtitle(for videoPath: String) async throws -> String? {
        try await gated {
            try await self.connectIfNeeded()
            let directory = (videoPath as NSString).deletingLastPathComponent
            let base = ((videoPath as NSString).lastPathComponent as NSString).deletingPathExtension
            let items = try await self.listItems(path: directory.isEmpty ? "/" : directory)
            let subtitles = items.filter { $0.isSubtitle && !$0.isDirectory }
            let exact = subtitles.first { ($0.name as NSString).deletingPathExtension == base }
            if let exact { return exact.path }
            return subtitles
                .filter { $0.name.lowercased().hasPrefix(base.lowercased() + ".") }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                .first?
                .path
        }
    }

    // MARK: - 闸门内实现（不可再取闸门）

    private func gated<T>(_ operation: () async throws -> T) async throws -> T {
        try await gate.withLock(operation)
    }

    private func connectIfNeeded() async throws {
        lock.lock()
        let already = connected
        lock.unlock()
        if already { return }
        try await manager.connectShare(name: share)
        lock.lock()
        connected = true
        lock.unlock()
        Diagnostics.log("smb connected")
    }

    private func listItems(path: String) async throws -> [SMBItem] {
        let directory = normalized(path)
        let raw = try await manager.contentsOfDirectory(atPath: directory)
        let items: [SMBItem] = raw.compactMap { entry in
            guard let name = entry.name, name != ".", name != ".." else { return nil }
            let isDirectory = entry.isDirectory
            let size = entry.fileSize ?? 0
            let modified = entry.contentModificationDate
            return SMBItem(
                name: name,
                path: join(directory, name),
                isDirectory: isDirectory,
                size: size,
                modified: modified
            )
        }
        return items.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func normalized(_ path: String) -> String {
        if path.isEmpty || path == "/" { return "/" }
        return path.hasPrefix("/") ? path : "/" + path
    }

    private func join(_ directory: String, _ name: String) -> String {
        directory == "/" ? "/" + name : directory + "/" + name
    }
}
