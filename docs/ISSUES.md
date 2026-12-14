# Issue 记录

## I-001：MP4（AVPlayer）偶尔跳转异常

- 状态：待修（用户 2026-12-14 报告）
- 现象：MKV 加载 pending/边界保护后基本稳定，但 MP4 仍偶尔出现跳转异常（跳下一句回弹/连跳异常）。
- 已知：MP4 使用 AVPlayer，和 VLCKit 的 Seek/时间回调语义不同；目前 MP4 也加了 pendingNavigation，但还没有像 MKV 那样做自动压力测试。
- 计划：
  1. 给 AVPlayer 加独立压力测试模式（next/prev/multi）；
  2. 采集 AVPlayer seek 后时间、当前句、pending 状态；
  3. 与 VLC 共用边界迟滞/向前跨句尾逻辑，或进一步抽 PlaybackCoordinator；
  4. 压力测试通过后再关闭此 issue。
- 暂不阻塞录音/AI 功能开发。

## I-002：VLC 字幕开关恢复略有延迟

- 状态：已知小问题；关掉再打开内嵌字幕有短延迟，功能可用。

## I-003：MKV 首次字幕提取慢

- 状态：已知；首次读取整份 MKV（313MB 本机 Python SMB 约 2 分钟），之后走 `.embedded.srt` / 本地缓存秒开。
- 计划：按需读取/跳过音视频 payload 的流式解析。

## I-004：MKV 字幕仅支持 S_TEXT/UTF8

- 状态：已知；ASS/PGS/图像字幕、字幕轨选择尚未支持。

## I-005：复习流程需求待澄清

- 状态：占位实现（认识/不认识 + 简单间隔）；用户要求最后单独设计，放在 Android 前。

## 录音跟读（进行中）

- 当前方案：暂停视频 → 录当前句（最长 15~20 秒）→ 回放录音；文件保存在 App `Documents/Recordings`。
- 未做：录音列表、与原句同步对比波形、跟读评分、自动“播放-暂停-录音”流程。
