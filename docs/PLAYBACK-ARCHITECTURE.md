# 播放架构：从双内核迁到 VLC-only

> 决策日期：2026-12-18。当前状态：Phase 1/2 完成；Phase 3 已实现并通过真机回归（`PlaybackSession` 接入 VLC、VLC 默认、单 `PlayerScreen`、AVPlayer 降级为 `LegacyAVPlayerScreen` 回退）；Phase 4（删除旧 AVPlayer 页）待执行。
>
> **2026-12-22 决策：AVPlayer 后续不再使用，播放统一走 VLCKit。** 回退开关
> `SMR_PLAYBACK_ENGINE=avplayer` 与 `LegacyAVPlayerScreen` 只保留代码做历史对照，不再维护、
> 不再作为新功能验收路径；Phase 4 执行时连同 `needsVLC` 分支一起删除。

## 1. 背景与决策

原先：MP4/MOV 走 AVPlayer，MKV/WebM/AVI 等走 MobileVLCKit。起因是 Phase 1 只用 MP4 验证学习功能，MKV 明确留到 Phase 2；Phase 2 加 VLCKit 时没有回头迁移 MP4，留下两套播放器（`PlayerScreen.swift` 1158 行 + `VLCPlayerScreen.swift` 1266 行）与重复的自动暂停/跳句/收藏/录音逻辑。

已确认的方向：

1. 目标 **VLC-only**：一个播放引擎、一套学习逻辑、一个播放页；
2. VLCKit 使用 **3.7.5 稳定版**（libvlc 3.0.24），不从 4.0 alpha 开始；
3. 短期不需要 PiP/AirPlay（当前 App 也没有实现）；
4. `PlaybackSession` 先用 Swift 实现，接口按 KMP 可移植设计；Android 时再抽共享状态机；
5. 分阶段迁移，先不依赖 NAS 的部分；保留 AVPlayer 回退开关，全部回归通过后才删除。

### VLCKit 版本

- 原集成（2026-12-12）用了 3.7.2；当时 3.7.5（2026-10-30）已发布，属于选型疏漏。
- 现已升级到 **3.7.5**（`MobileVLCKit-3.7.5-a213fd11-6de05adc.tar.xz`，libvlc 3.0.24），`scripts/bootstrap-vlc.sh` 固定 3.7.5 并写 `vendor/.vlc-version` 标记。
- 4.0 alpha（a27/a28，2026-12）有 PiP、暂停态 seek/time 修复，但仍是 alpha 且 CocoaPods 分发结束、只走 SPM；正式版暂不采用。

## 2. 目标架构

```text
来源层：SMBClient / LocalRangeServer / 本地文件
                    │
                    ▼
播放引擎适配层：PlaybackEngine（VLCKit 实现；迁移期可有 AVPlayer 适配器）
  · load / play / pause / seek(to:, precise:)
  · 时间、时长、播放状态、速率、错误
                    │
                    ▼
学习会话层：PlaybackSession（引擎无关，唯一实现）
  · 台本 lines / currentIndex / pending seek / grace
  · 自动暂停 / 连续 / 单句循环
  · 收藏跳转、回句首、历史续播
  · 录音目标句、字幕偏移、翻译/词汇触发
                    │
                    ▼
唯一 UI：PlayerScreen + TranscriptPane + RecorderBar
```

- 引擎差异（VLC 暂停态 `player.time` 回传旧值、Seek 提前落点、10Hz 轮询等）封在适配层；
- 所有学习行为只在 `PlaybackSession` 实现一次；
- `PlaybackSession` 只依赖 Foundation + `SubtitleLine`，可编译为纯逻辑测试，后续可搬 KMP。

### `PlaybackSession` API（已实现）

文件：`ios/ShadowReading/Playback/PlaybackSession.swift`

- `begin(_ origin:now:) -> [PlaybackAction]`：收藏 / 历史续播 / 指定句的首跳；
- `tick(time:isPlaying:now:) -> [PlaybackAction]`：时间回流，输出 `.pause / .seek / .play / .setAwaitingReplay / .log`；
- `seekToLine / jump / replayCurrent / seek(to:)`；
- `lineIndex(at:)`、`recordingLineIndex()`；
- 配置：`boundaryTolerance=0.06`、`pendingClearMargin=0.03`、`pendingOvershootWindow=0.75`、`pendingTimeout=3.0`、`graceDuration=0.5`、`rewindLead=0.02`。

已覆盖的边界规则（与 v0.9.5 两套播放器修复后的行为一致）：

- pending 必须**越过目标 30ms** 才清除；提前落点/回抖不清；
- 清除后进入 grace 窗口（0.5s），锁定目标句，忽略回抖；
- 收藏跳转首次播完回到目标句句首 +20ms；后续重播恢复正常句尾暂停；
- 普通跳句/续播播完停在句尾；单句循环回句首；连续模式不暂停；
- pending 超时保持目标句；越过目标 >0.75s 按实际时间更新并放弃收藏回句首。

## 3. 风险清单

| 风险 | 现状/影响 | 应对 |
| --- | --- | --- |
| MP4 在 VLC 下的体验 | 本地 A/B：AVPlayer 与 VLC 3.7.5 自动暂停均 6.00s；VLC 本地全新起播需等转场结束（见下）；SMB MP4、4K 仍待 NAS 回归 | `SMR_PLAYBACK_ENGINE=vlc` 对比；不通过不切默认；本地全新起播延迟 0.8s |
| VLC 本地全新起播 vout 创建失败 | 3.7.2 / 3.7.3 / 3.7.5 均复现；`hasVout=false`（vout 根本没创建），不是黑帧；libvlc 3.x OpenGLES vout 在 `Open` 失败后不重试；本地起播若在 `fullScreenCover` 转场完成前开始即触发 | 本地全新起播等 0.8s 转场结束再 `play()`（已实现）；SMB 有缓存、续播/收藏有 Seek 不受影响；不改 Session/Seek |
| 已有功能回归 | 自动暂停/跳句/收藏/录音/续播/翻译/词汇/遮条/本地视频/快捷键 | 以 v0.9.5 为基线逐项回归 + 压力测试；保留 AVPlayer 回退 |
| VLCKit 版本 | 已升 3.7.5；4.0 alpha 不用于正式版 | 3.7.5 单独回归 MKV；4.0 只观察 |
| 系统能力 | 无 PiP/AirPlay；当前未实现，无现有回归 | 已确认短期不需要；若以后要，评估 4.0 或保留 AVPlayer |
| 字幕策略 | MP4 用外挂 SRT + SwiftUI 字幕；MKV 有 VLC 内嵌轨 + 提取 SRT | 学习台本/翻译/自动暂停统一以解析 lines 为准；VLC 原生字幕只兜底无法提取的轨 |
| 性能/耗电 | VLC 解 MP4 可能比 AVPlayer 重 | 测启动/seek 延迟、30 分钟播放 CPU/发热/耗电 |
| LGPL/体积 | 94MB 框架与 LGPL 已存在；合并不会新增或减少 | 保留许可证/源码提供说明；上架前复核 |
| Android 移植 | VLCKit 仅 iOS；Android 需 LibVLC 或 Media3 | 复用的是 `PlaybackSession` 状态机，不是 Swift 播放器代码 |
| 迁移范围失控 | 顺手改字幕/UI 易回归 | 分阶段提交；先 A/B，再统一 Session/UI，最后删 AVPlayer |

## 4. 分阶段计划与当前进度

- **Phase 0 基线**：NAS 可用后录制 v0.9.5 MP4/MKV 的自动暂停、跳句、收藏、录音基线；补 MP4 压力测试。（待 NAS）
- **Phase 1 VLCKit 3.7.5**：✅ 已升级、构建成功（libvlc 3.0.24）；真机本地回归待解锁验证。
- **Phase 2 A/B 开关与本地验证**：✅ `SMR_PLAYBACK_ENGINE=vlc|avplayer` 已加；真机本地 A/B 完成：
  - 全新 MP4 `demo`：AVPlayer 画面正常、自动暂停 6.00s；VLC 3.7.5 等转场后起播画面正常、自动暂停 6.00s；
  - 全新 MKV `mini-test`：VLC 3.7.5 画面正常、自动暂停 3.03s；
  - **VLC 黑屏根因（2026-12-18 定位）**：3.7.2（libvlc 3.0.22 线）、3.7.3（3.0.23）、3.7.5（3.0.24）均复现；日志显示 0.3–2.0s 内 `hasVout=false`、`subviews=0`，但 `videoSize=(1280,720)`、`playing=true`，即 **vout 根本没创建**。对应 libvlc 3.x `modules/video_output/ios.m`：`Open()` 创建 `VLCOpenGLES2VideoView` 后立即 `makeCurrent/doResetBuffers`，若此时 `fullScreenCover` 转场未完成、`CAEAGLLayer` 尚未就绪导致 framebuffer 不完整，`Open` 直接失败；之后不会自动重试，直到下一次 Seek/重建 vout。SMB 有 1.5s 网络缓存、历史续播/收藏跳转有 Seek，所以之前未暴露；本地全新起播最快，触发失败。
  - 试过并否决：`didMoveToWindow`/`layoutSubviews` 就绪后 play（仍失败）；0.3s 延迟（失败）；0.5s 后 `hasVout` 条件重试 Seek（画面恢复但起播卡约 6s）；0.5s 无条件 prime Seek（有效但改了起播 Seek 行为）。**最终采用**：本地文件全新起播（无历史/无收藏跳转）延迟 0.8s 再 `play()`，等转场结束；SMB/续播/收藏跳转完全不改；Session/自动暂停/收藏逻辑零改动。`SMR_VLC_NO_START_DELAY=1` 可复现黑屏（调试）。
  - 社区/上游：未找到 3.x 该精确场景的独立 issue；相关同类问题都在 4.0 新 `samplebufferdisplay` 后端：[VLCKit #743](https://code.videolan.org/videolan/VLCKit/-/issues/743)、[#761](https://code.videolan.org/videolan/VLCKit/-/work_items/761)、[#759](https://code.videolan.org/videolan/VLCKit/-/work_items/759)、[vlc-ios #2515](https://code.videolan.org/videolan/vlc-ios/-/issues/2515)。结论：属于 3.x 旧 OpenGLES vout 的固有限制 + 我们的起播时机，不深挖/不修 VLC 库；后续若升级 4.0 再评估是否消失。
  - 证据：`docs/evidence/ab-mp4-avplayer.png`、`ab-mkv-vlc375-final.png`、`ab-vlc-delay-final.png`、`ab-372-no-prime.png`、`ab-373-no-prime.png`；
  - **SMB A/B（2026-12-18，VPN 下）**：
    - 全新 SMB MP4（S01E03，外挂 SRT）走 VLC：正常，自动暂停 `autopause line=0 end=14.88`；
    - 历史续播（S01E03）初测卡 0.0s：VLC 原来固定 1s 后 `player.time = target`，SMB MP4 起播未就绪时 Seek 被吞；改为“等首次时间回调 >80ms 再应用初始 Seek（有外挂字幕最多等 lines 2s）”后正常：`history pending idx=0 target=10.15` → `autopause line=0 end=14.88`；
    - 无外挂 SRT 的 SMB MP4 不再误走 MKV 内嵌字幕扫描（`extract skip non-matroska`）；
    - SMB MKV 收藏跳转（Bluey 60.80s）：`initial pending idx=13` → `autopause favorite line=13 rewind=60.82`，正常回句首；
    - 证据：`docs/evidence/ab-smb-mp4-avplayer.png`、`ab-smb-mp4-vlc-fresh-s01e03.png`、`ab-smb-mp4-vlc-history.png`、`ab-smb-mp4-vlc-favorite.png`；
  - 待 NAS：4K HEVC、跳句/录音/翻译等全量交互回归（Phase 3 后统一跑）。
- **Phase 3 统一 Session + 单播放器 UI**：✅ 已完成（2026-12-18）：
  - `PlaybackSession` 接入 VLC 模型（`VLCPlayerViewModel`）：删除模型内手写 pending/自动暂停/收藏回句首状态；VLC 只执行 `PlaybackAction` 并回传时间；暂停态 `player.time` 回传旧值/暂停后 Seek 被覆盖等 VLC 特性仍封在适配层；
  - 修复暂停态 tick bug：自动暂停后 `isPlaying=false` 时保持目标句高亮与 `awaitingReplay`（否则短句自动暂停会被边界容差滚到下一句）；压力测试从 2/3 失败 → 3/3 通过；
  - 默认所有格式走 VLC（`PlaybackItem.needsVLC` 默认 true）；`SMR_PLAYBACK_ENGINE=avplayer` 回退到旧 AVPlayer 页；
  - 主播放页统一为 `PlayerScreen`（原 VLC 页）：页头改浅色、补「挡条」菜单/拖动层/设置面板、模式菜单支持单句循环；旧 AVPlayer 页重命名为 `LegacyAVPlayerScreen` / `LegacyAVPlayerViewModel`；
  - 真机回归（NAS/VPN + 本地）：
    - 纯逻辑测试 78/78；UI 层仍有一份旧 AVPlayer 逻辑（回退用，不参与默认路径）；
    - SMB MP4（S01E03）默认 VLC：全新/历史续播/收藏跳转（5:36→5:36 回句首）/自动暂停均正常；
    - SMB MKV（Bluey）：自动暂停压力 3/3；`next` 跳句 6/6，0 MISMATCH；
    - 本地全新 MP4（延迟 0.8s 规避 vout 失败）+ 挡条显示正常；AVPlayer 回退正常；
    - 4K MKV（YP-4KU）可正常出画面；首次内嵌字幕提取仍慢（已知限制，autopause 需等待字幕/缓存）；
    - VPN/虚拟局域网下首页与 NAS 加载正常（v0.9.6 热修已合并）。
  - 2026-12-18 追加修复：往回跳 pending 被旧时间清掉（I-013，`pendingIsInitial` + 显式 `.rewind` 动作）、VLC 音频会话中断处理与慢供流诊断（I-014，待用户复测中段无声）；
  - 待用户验收项：录音、翻译/词汇、挡条设置面板、4K 字幕提取完成后的自动暂停、长时播放/耗电、音频中段无声复测；通过后进入 Phase 4。
- **Phase 4 删除 AVPlayer 路径**：已决策执行（AVPlayer 不再使用），尚未动手；删除 `LegacyAVPlayerScreen`/`LegacyAVPlayerViewModel` 与 `needsVLC` 分支，回滚依赖 tag。删除前不再向该路径加新功能，也不做回归。

## 5. 测试入口

```bash
./scripts/test-playback-session.sh        # PlaybackSession 纯逻辑测试（76 项，不依赖 NAS/设备）

# 真机/模拟器 A/B（本地视频，不需要 NAS）
SMR_DEBUG_LOCAL=1 SMR_AUTOOPEN_LOCAL=1 SMR_PLAYBACK_ENGINE=vlc  # 本地 demo.mp4 / mini-test.mkv 走 VLC
SMR_DEBUG_LOCAL=1 SMR_AUTOOPEN_LOCAL=1                          # 默认：MP4 走 AVPlayer，MKV 走 VLC
```

本地测试素材：设备 `Documents/LocalMedia/demo.mp4 + demo.srt`（用户原有）；A/B 临时文件 `ab-*` / `mini-test*` 与对应历史记录已清理。`SMR_DEBUG_MASK=1` 可临时开启挡条测试，`SMR_RESET_MASK=1` 重置为默认关闭。

## 6. 验收标准（Phase 3/4 前必须满足）

- MP4/MKV 自动暂停 12/12、跳句 20/20，无漏暂停/误暂停；
- 连续两句收藏分别回到各自句首，高亮正确；
- 录音目标句 3/3 正确，不串句；
- 翻译/词汇/遮条/倍速/偏移/续播/本地视频/快捷键与 v0.9.5 一致；
- 启动/seek 延迟、CPU/耗电无明显回退；
- 无新增崩溃/看门狗日志。
