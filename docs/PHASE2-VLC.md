# Phase 2 格式支持：MKV / HEVC / Opus / 内嵌字幕（VLCKit）

## 已完成（v0.5.0 真机）

- 集成 MobileVLCKit 3.7.2（VideoLAN，LGPL-2.1；设备 slice 约 94MB，动态嵌入）。
- 按扩展名自动选引擎：mp4/mov/m4v 继续 AVPlayer；mkv/webm/avi/ts/m2ts/flv/wmv 走 VLCKit。
- 真机验证 `YP-4KU.Bluey.S03E01U.Perfect.mkv`：
  - 4K HEVC Main10 10-bit 视频正常；
  - Opus 音频正常（有声音）；
  - **内嵌 SRT 字幕由 VLC 渲染**（截图里 `[Music resumes]` / `Oop, it's not straight.`）；
  - 播放/暂停/拖动/倍速/断点续播/一键关字幕（VLC track）可用。
- 证据：`docs/evidence/vlc-mkv-final.png`。

## 已完成（v0.6.0）：iPad 端内嵌字幕提取

- 新增 `MKVSubtitleExtractor`（Swift/EBML）：在 iPad 上直接读 MKV，提取 `S_TEXT/UTF8` 字幕轨的文本 + 时间轴；
- 用户 Bluey MKV 实测提取 176 条 cue（Python/ffmpeg 对照时间轴一致）；
- 提取结果写入 `Documents/SubtitleCache`，第二次打开秒开，不再重复扫 300MB；
- VLC 播放页恢复：
  - 自绘英文字幕叠字；
  - 右侧逐句台本、点句跳转；
  - 自动暂停/重播当前句；
  - 词汇抽取/KMP 词汇入库（170 词）；
  - 断点续播、倍速、一键关字幕。
- 证据：`docs/evidence/phase2-vlc-learning.jpg`。

## 当前限制（下一步）

1. **MKV 字幕还没有中文翻译**：目前只有英文叠字/台本；下一步把 Apple/AI 翻译接到 VLC 学习层。
2. 首次提取 313MB MKV 需要读取整份文件（本机 Python SMB 约 2 分钟）；真实 NAS 会快，但应改成流式/按需读取，减少内存与时间。
3. 暂不支持 ASS/PGS/图像字幕、字幕轨选择；先覆盖 SRT 文本轨。
2. 暂不支持音轨/字幕轨选择、字幕样式、ASS 定位。
3. 只测了 4K HEVC/Opus MKV；其他容器/编码还要抽样。
4. VLCKit 为 LGPL：动态嵌入、保留许可证；正式上架前做合规确认。

## 建议下一步

优先做 **MKV 内嵌字幕提取**（把 SRT 文本 + 时间轴喂给现有学习层）：

- 方案 A：自己写最小 MKV/EBML `S_TEXT/UTF8` 提取器（无额外依赖，体积小；工作量中等）；
- 方案 B：引入 FFmpeg/libavformat（体积大、授权复杂，但格式覆盖最全）；
- 先支持用户这类 SRT 字幕轨，ASS/PGS 后续。

完成后再进入 AI 整句学习/离线词典/发音。

## v0.7.1 追加

- 提取字幕优先写回源目录：`<视频名>.embedded.srt`（SMB 写入 / 本地写入）；无权限时保留 `Documents/SubtitleCache` 本地缓存。小 MKV 已验证能在 NAS 目录生成该文件。
- 下次播放优先读源目录的 `.embedded.srt` / 本地缓存，不再扫整部 MKV；首次提取仍受整文件读取限制。
- 提取改为 8MB 分块读取，标题栏显示百分比。
- MKV 播放页接入 Apple 本地翻译 + 可选 AI 翻译（和 MP4 共用缓存/设置）；叠字与台本显示中文。
- MKV 快捷键/操作与 MP4 对齐：空格播放/暂停（暂停后重播）、←/a 上一句、→/d 下一句、↓/s 重播、u 自动暂停、e/c/b 英/中/中英、p 倍速、z/x 字幕偏移。
- 字幕按句合并：间隔 <1.5s、最多 4 个碎片、总长 ≤12s/200 字符；音乐/音效不合并。Bluey MKV 172→154 条，MP4 78→66 条；自动暂停按合并后的句子边界停。

## App 体积

- 当前 Debug App 约 **104MB**，其中 VLCKit 框架约 **95MB**；发布包会因裁剪/压缩不同。

## v0.7.2：翻译台本显示统一

- 抽出共用 `TranscriptPane`，MP4/MKV 都用同一份台本 UI；修复 MKV 叠字有中文但台本不显示中文的问题。
- 翻译数据本身早就在 `SubtitleLine.cn` 里，问题是 VLC 台本视图单独实现时漏了中文分支。
- 播放引擎（AVPlayer/VLCKit）仍各自有自动暂停/Seek 实现；显示层已统一，后续可把学习状态抽成共享 Session 避免再次漂移。
