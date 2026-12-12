# K2 Phase 0 验收结果（2026-12-12）

设备：iPad Pro 11-inch 3rd gen（iPad13,6），iPadOS 27.0.1；Xcode 27.2；真实 SMB2 测试服务 + 60s MP4/双语 SRT。

## 验收表

| # | 验收项 | 结果 | 证据/说明 |
| --- | --- | --- | --- |
| A1 | 可复现构建 | ✅ | XcodeGen 生成工程；KMP → iOS framework；签名构建成功；脚本在 `scripts/` |
| A2 | KMP 集成 | ✅ | Kotlin 2.5.0 framework 静态链接；Swift `SharedSRT` 调用；`macosArm64Test` 通过 |
| A3 | SMB 直连 | ✅ 部分 | 登录/列目录/读 SRT/读 MP4 成功；SMB 日志 1300+ 次读；Keychain 未走真实保存（Phase 0 用 env） |
| A4 | 播放与 Range | ✅ 部分 | AVPlayer 播放 60s MP4、拖动/循环可用；Range 服务按请求读取；未做 1GB/字节级证明 |
| A5 | 字幕同步 | ✅ | KMP 解析 10 句双语；叠字与台本高亮随 10.8s 播放同步；点句跳转/单句循环用户确认 |
| A6 | 性能底线 | ❌ 未测 | 仅 60s/21MB；起播/Seek/内存未量化 |
| A7 | 证据 | ✅ | `docs/evidence/phase0-ipad.jpg`、SMB debug 日志、构建日志、测试报告 |
| A8 | Go/No-Go | **GO（K2）** | 架构可行；问题集中在音频/交互/性能，不需要换核心方案 |

## 关键结论

- **K2 可行**：KMP + SwiftUI + AMSMB2 + 本地 Range + AVPlayer 全链路在真机跑通。
- **SMB 直连可行**：无需 NAS 服务端；本地 Range 服务的方案成立，后面加 VLCKit 也复用同一数据源。
- **KMP 价值成立**：SRT 解析已由共享核心完成，Android 之后可复用；但 Phase 0 只验证了一个能力。
- **主要风险从架构转为细节**：音频会话、自动暂停/空格、真实 NAS/大文件、MKV/H.265。

## 已知问题

见 README「Phase 0 已知问题」。优先项：
1. 自动暂停 + 空格重播（按你的反馈）替代默认单句循环；
2. AVAudioSession + 真实语音视频；
3. 1GB/长时性能；
4. Keychain 真实保存；
5. Phase 2 再引入 MKV/VLCKit。
