# Token 账本（Phase 0）

> 说明：当前会话没有直接暴露精确 token 计量，以下为按上下文规模/工具输出量级的**粗估**，用于 Phase 1 预算控制，不作为精确账单。

| 阶段 | 内容 | 粗估 token |
| --- | --- | --- |
| 0A | SwiftUI + AMSMB2 + 本地 Range + AVPlayer + SRT（含真机权限/签名调试） | 500k~750k |
| 0B | JDK/Gradle + KMP 核心 + framework + Xcode 集成 + 真机验证 | 300k~500k |
| 合计 | Phase 0 | **约 0.9M~1.2M**（略超 1M 上限，主要消耗在工具链/SDK 下载、编译日志、真机权限与签名反复） |

主要 token 消耗点（Phase 1 可优化）：
1. Xcode/SwiftPM/Gradle 首次下载与编译日志；
2. macOS 沙盒导致 SwiftPM/Gradle/sandbox-exec 失败后的重试；
3. 真机 local network 权限在重装后重置，反复授权；
4. 依赖静态/动态链接问题（AMSMB2 framework 未嵌入 → 闪退）；
5. 多轮截图/设备日志确认。

Phase 1 预算建议（待确认）：0.8M~1.2M，按「交互/音频/性能/词表」四块拆分，每块结束给实际可见输出规模与验收。
