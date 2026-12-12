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

## 当前限制（下一步）

1. **内嵌字幕还不能进入我们的学习层**：VLCKit 只暴露字幕轨道名称/索引，不暴露字幕文本；所以 MKV 暂时没有：
   - 中文翻译叠字；
   - KMP 词汇抽取/词汇工坊入库；
   - 自动暂停/空格重播（需要 cue 时间轴）；
   - 右侧逐句台本。
2. 暂不支持音轨/字幕轨选择、字幕样式、ASS 定位。
3. 只测了 4K HEVC/Opus MKV；其他容器/编码还要抽样。
4. VLCKit 为 LGPL：动态嵌入、保留许可证；正式上架前做合规确认。

## 建议下一步

优先做 **MKV 内嵌字幕提取**（把 SRT 文本 + 时间轴喂给现有学习层）：

- 方案 A：自己写最小 MKV/EBML `S_TEXT/UTF8` 提取器（无额外依赖，体积小；工作量中等）；
- 方案 B：引入 FFmpeg/libavformat（体积大、授权复杂，但格式覆盖最全）；
- 先支持用户这类 SRT 字幕轨，ASS/PGS 后续。

完成后再进入 AI 整句学习/离线词典/发音。
