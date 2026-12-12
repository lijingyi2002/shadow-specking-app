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

## Phase 1 粗估（2026-12-12）

| 块 | 内容 | 粗估 token |
| --- | --- | --- |
| P0 | 自动暂停/键盘/自绘播放器/挡条/台本/音频/大文件 Range | 350k~500k |
| P1 | Apple 翻译 + AI provider/设置 + 缓存 | 200k~300k |
| P2 | KMP 词汇抽取 + 词汇卡 + 单词释义 | 150k~250k |
| 调试 | 真机安装/权限/截图/布局/跳句缓存 | 200k~300k |
| 合计 | Phase 1 | **约 0.9M~1.35M** |

仍无精确 token 计量；数字按上下文与工具输出量级估算。Phase 1 已完成，Phase 2 预算另议。
