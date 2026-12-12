import Foundation

/// 轻量诊断日志：崩溃后下次启动仍能读到最后阶段，便于定位概率性退出。
enum Diagnostics {
    static let fileURL: URL? = {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("diagnostics.log")
    }()

    static func log(_ message: String) {
        guard let url = fileURL else { return }
        let formatter = ISO8601DateFormatter()
        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: url.path) {
            if let handle = try? FileHandle(forWritingTo: url) {
                try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            }
        } else {
            try? data.write(to: url)
        }
    }

    static func current() -> String {
        guard let url = fileURL, let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }
}
