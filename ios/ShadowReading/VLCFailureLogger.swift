import Foundation
import VLCKit

/// 把 VLCKit 的警告/错误写入 diagnostics.log，排查后台恢复后不起播。
final class VLCFailureLogger: NSObject, VLCLogging {
    static let shared = VLCFailureLogger()
    var level: VLCLogLevel = VLCLogLevel(rawValue: 1) ?? VLCLogLevel(rawValue: 0)!

    func handleMessage(_ message: String, logLevel: VLCLogLevel, context: VLCLogContext?) {
        Diagnostics.log("vlclog level=\(logLevel.rawValue) \(message)")
    }
}
