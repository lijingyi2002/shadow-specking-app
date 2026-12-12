# K2 · Phase 0 计划（待确认）

> 目标：用最小成本验证 K2 的四个高风险假设，不追求完整功能。  
> 状态：**未开始，等待确认**。确认后才安装工具链、创建工程和写代码。

## 1. 本阶段要验证什么

1. **KMP 核心 + SwiftUI/Xcode 能顺畅集成**：Kotlin 共享模块能编译成 iOS framework，SwiftUI 能调用，测试能跑。
2. **iPad 端能直连 SMB**：浏览目录、读取文件、凭据安全存储，不依赖 NAS 上的服务端。
3. **MP4 能流式播放**：App 内本地 HTTP Range 服务把 SMB 文件喂给 AVPlayer，拖动/续播正常，不是先下载整部视频。
4. **SRT 字幕能叠在原生播放器上**：KMP 核心解析 SRT，SwiftUI 按播放时间显示当前句，跳句/单句循环可用。

## 2. 非目标（本阶段明确不做）

- MKV / H.265 / VLCKit（Phase 2）
- 完整词汇工坊 UI、复习模式、CSV 导出
- 录音跟读、AirPlay/PiP、后台播放
- Android、NAS 服务端、App Store 发布
- 正式视觉设计（只做能验证功能的简单界面）

## 3. Phase 0 技术方案

- iOS/iPadOS App：SwiftUI，iPad 优先；
- 共享核心：Kotlin Multiplatform，Phase 0 只放 **SRT 解析 + 当前句定位** 两个最小能力，验证链路；
- SMB：Swift 侧通过 SPM 引入 AMSMB2（libsmbclient 封装）；后续评估 libsmb2 备选；
- 播放：App 内 `Network.framework` 起 localhost HTTP Range 服务 → AVPlayer；
- 字幕：KMP 解析 SRT，SwiftUI 覆盖层渲染；
- 凭据：Keychain；
- 工程生成：XcodeGen（避免手改 pbxproj）；
- 测试媒体：本机 SMB 测试服务 + 自生成 MP4/SRT；同时准备接近真实 NAS 的 1GB 文件做 Seek 压测。

## 4. 交付物

- 新仓库骨架（建议 `shadow-reading-app/`）：
  ```text
  core/        KMP 共享模块 + 测试
  ios/         SwiftUI iPad App + Xcode 工程
  scripts/     工具链安装、构建、测试
  docs/        本计划、验收记录、token 账本
  ```
- 可构建运行的 Phase 0 demo（SMB 设置页 → 文件列表 → 播放器 → 字幕）；
- KMP 单测报告 + iOS 构建日志 + 播放/拖动截图或录屏；
- Phase 0 验收表（逐项 pass/fail）+ token 实际消耗；
- Go/No-Go 结论：K2 是否继续，或需要调整（换 SMB 库/换播放路径）。

## 5. 验收标准（逐项可测）

| # | 验收项 | 通过标准 |
| --- | --- | --- |
| A1 | 可复现构建 | 干净目录执行 `./scripts/bootstrap.sh` + `./scripts/build-ios.sh` 能构建出 App；KMP framework 自动生成；除签名外无需手点 Xcode |
| A2 | KMP 集成 | KMP 的 SRT 解析与「当前句」函数有单元测试且通过；SwiftUI 实际调用同一份核心代码 |
| A3 | SMB 直连 | App 内填 host/share/user/password 能列目录；密码错误/网络不可达有明确错误；凭据只存 Keychain |
| A4 | 播放与 Range | SMB 上的 MP4 可播放；服务端日志显示按 Range 读取，不是整文件先下载；拖动 3 次成功；退出重进能续播 |
| A5 | 字幕同步 | 外挂 SRT 正确加载；当前句与音频误差 ≤100ms；点台本跳句、单句循环可用 |
| A6 | 性能底线 | 首次起播 ≤3s（局域网）；单次 Seek 响应 ≤1.5s；30 分钟播放内存 ≤250MB；无崩溃 |
| A7 | 证据 | 构建日志、KMP 测试输出、SMB Range 日志、运行截图/录屏、token 账本齐全 |
| A8 | 结论 | 产出 Go/No-Go 备忘录：继续 K2、换 SMB 库、或调整播放方案 |

## 6. 阶段拆解与 token 预算

| 步骤 | 内容 | 预算 |
| --- | --- | --- |
| 0A | 风险验证：SwiftUI + AMSMB2 + localhost Range + AVPlayer + SRT（暂不接 KMP） | 300k~500k |
| 0B | 架构验证：最小 KMP 模块 + framework + Xcode 集成 + 共享 SRT 解析 + 测试 | 200k~350k |
| 合计 | Phase 0 | **500k~850k**（建议上限 1.0M 含返工） |

止损规则：0A 如果消耗 500k token 仍无法在模拟器/真机播放 SMB 上的 MP4，暂停并重新评估 SMB/播放方案，不继续堆功能。

## 7. 前置条件与当前环境阻塞

- ✅ Xcode 27.2 已安装；
- ⚠️ 当前 **没有可用的 iOS Simulator runtime**（`simctl` 列表为空）；需要二选一：
  - 下载 iOS Simulator runtime（体积大，耗时/占磁盘），或
  - 用你的 iPad 真机 + Xcode 签名调试；
- ⚠️ 没有 JDK / Gradle / CocoaPods / XcodeGen：需要安装（JDK 与 Gradle 可装在 workspace 内）；
- 需要测试 SMB 端点：优先本机起临时 SMB 服务；真实 NAS 验证留到 Phase 1；
- 需要你确认 token 预算与仓库/包名。

## 8. 风险与回退

| 风险 | 影响 | 回退 |
| --- | --- | --- |
| AMSMB2/libsmbclient 集成或许可问题 | SMB 直连受阻 | 换 libsmb2（LGPL）或自研最小 SMB2 读客户端 |
| KMP + Xcode 集成摩擦 | 拖慢 0B | 直接生成 XCFramework，不用 CocoaPods；保留 Swift-only 路径做对比 |
| AVPlayer + localhost Range 的 ATS/稳定性 | 播放失败 | 用 `NSAllowsLocalNetworking` 或 AVAssetResourceLoader |
| SMB 大文件 Seek 慢 | 体验不达标 | 预读窗口/缓存策略；必要时换 SMB 库 |
| 没有模拟器 runtime | 无法跑验收 | 下载 runtime 或走真机签名 |

## 9. 测试计划（Phase 0）

- KMP `commonTest`：SRT 解析（普通/双语/异常）、当前句定位、时间边界；
- Swift 集成：SMB 列目录、错误路径、Keychain 读写、Range 响应码/边界；
- 端到端：1GB MP4 起播、3 次拖动、退出重进续播、SRT 跳句/循环；
- 证据留存：日志、录屏、验收表。

## 10. 需要你确认

1. Phase 0 token 上限是否按 **1.0M** 控制（预算 500k~850k）？
2. iOS 运行目标：**下载模拟器 runtime** 还是 **用你的 iPad 真机**（需要 Xcode 签名）？iPad 型号/iOS 版本？
3. 测试 SMB：Phase 0 先用本机临时 SMB + 自生成 MP4/SRT，可以吗？还是必须一开始连你的真实 NAS？
4. 仓库名 `shadow-reading-app`、Bundle ID（如 `com.lizhenbang.shadowreading`）是否可用？
5. 是否接受 AMSMB2/libsmbclient（LGPL）作为 Phase 0 的 SMB 依赖？
