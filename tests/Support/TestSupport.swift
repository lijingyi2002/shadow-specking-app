import Foundation

// 新增纯逻辑/本机集成测试套件共用的小工具。
// 与 tests/PlaybackSessionTests.swift 分开编译（那套自带 check/failures），避免重复符号。

var failures = 0
var passed = 0

func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if condition {
        passed += 1
    } else {
        failures += 1
        print("FAIL [line \(line)] \(message)")
    }
}

/// 看门狗：套件挂死（死锁/等待超时）时以非零码退出，避免 CI 卡住。
func startWatchdog(seconds: Double = 60) {
    Task.detached {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        print("TIMEOUT: 套件超过 \(Int(seconds))s 未结束")
        exit(2)
    }
}

func finish(_ suite: String) -> Never {
    print("\(suite): \(passed) passed, \(failures) failed")
    exit(failures == 0 ? 0 : 1)
}
